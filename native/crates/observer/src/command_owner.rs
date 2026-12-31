//! Native authoring effects. A caller result, root exit and reader retirement
//! are different observations. The original worker owns a pending spawn, child
//! and both readers until they have returned; an expired caller cannot detach
//! that worker or start another command in the same inspection.
use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    fs::{self, File, OpenOptions},
    io::{Read, Write},
    path::{Path, PathBuf},
    process::{Command, ExitStatus, Stdio},
    sync::{mpsc, Mutex, OnceLock},
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};
use wait_timeout::ChildExt;
mod scope_receipt;

const CHANNEL_LIMIT: usize = 8_388_608;
const COMMAND_LIMIT: usize = 128;
const INSPECTION_CAPACITY: usize = 4;

#[derive(Clone, Debug)]
pub struct Tool {
    pub path: PathBuf,
    pub sha256: String,
}

impl Tool {
    pub fn checked(path: PathBuf, sha256: String) -> Result<Self> {
        if !path.is_absolute() { bail!("native tool path must be absolute"); }
        for ancestor in path.ancestors() {
            let metadata = fs::symlink_metadata(ancestor)?;
            if metadata.file_type().is_symlink() { bail!("linked native tool route"); }
            #[cfg(windows)] {
                use std::os::windows::fs::MetadataExt;
                if metadata.file_attributes() & 0x400 != 0 { bail!("reparse native tool route"); }
            }
        }
        let tool = Self { path: canonical(&path)?, sha256 };
        tool.verify()?;
        Ok(tool)
    }

    pub fn verify(&self) -> Result<()> {
        if !self.path.is_absolute() || canonical(&self.path)? != self.path {
            bail!("tool route must be an absolute canonical executable");
        }
        if self.sha256.len() != 64
            || !self.sha256.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
            || hash_file(&self.path)? != self.sha256
        {
            bail!("selected native tool identity changed");
        }
        Ok(())
    }
}

fn canonical(path: &Path) -> Result<PathBuf> {
    let selected=fs::canonicalize(path)?;
    let text=selected.to_str().context("UTF-8 canonical tool route required")?;
    #[cfg(windows)] {
        let text=text.strip_prefix(r"\\?\").unwrap_or(text);
        if text.as_bytes().get(1)!=Some(&b':') { bail!("local native tool drive route required"); }
        Ok(PathBuf::from(text))
    }
    #[cfg(not(windows))] { let _=text;Ok(selected) }
}

/// Compiler routes, the actual native Python image and its scope source are
/// independently selected and hashed. No PATH/rustup re-resolution is authority.
#[derive(Clone, Debug)]
pub struct Tools {
    pub cargo: Tool,
    pub rustc: Tool,
    pub rustdoc: Tool,
    pub python: Tool,
    pub native_owner: Tool,
}

impl Tools {
    pub fn verify(&self) -> Result<()> {
        self.cargo.verify()?;
        self.rustc.verify()?;
        self.rustdoc.verify()?;
        self.python.verify()?;
        #[cfg(windows)] {
            if self.python.path.parent().and_then(Path::file_name).and_then(|name|name.to_str())
                .is_some_and(|name|name.eq_ignore_ascii_case("scripts")) {
                bail!("actual native Python image required; a venv redirector cannot own the scope helper");
            }
        }
        self.native_owner.verify()
    }
}

#[derive(Default)]
struct Lane {
    occupied: usize,
    fenced: bool,
}

fn lane() -> &'static Mutex<Lane> {
    static LANE: OnceLock<Mutex<Lane>> = OnceLock::new();
    LANE.get_or_init(|| Mutex::new(Lane::default()))
}

struct Pending {
    ordinal: usize,
    program: Tool,
    worker: JoinHandle<Completion>,
}

pub struct Owner {
    end: Instant,
    timeout_ms: u64,
    receipt: PathBuf,
    tools: Tools,
    commands: Vec<Value>,
    pending: Option<Pending>,
    failed: bool,
    finished: bool,
    observer: Option<mpsc::SyncSender<Event>>,
}

/// Fixed, non-authoritative diagnostic events. A full/dropped sink never holds
/// the native owner. Qualification uses these observed boundaries as barriers.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Event { Acquired(u32), RootExit(u32), Retired(u32) }

pub struct Output {
    pub status: ExitStatus,
    pub stdout: Vec<u8>,
    pub stderr: Vec<u8>,
}

struct Channel {
    bytes: Vec<u8>,
    eof: bool,
    exceeded: bool,
    sha256: String,
    observed_bytes: u64,
}

struct Completion {
    output: Option<Output>,
    record: Value,
    retired: bool,
}

impl Owner {
    pub fn new(tools: Tools, timeout_ms: u64, receipt: PathBuf) -> Result<Self> {
        let start = Instant::now();
        if !(1..=600_000).contains(&timeout_ms) || !receipt.is_absolute() || receipt.exists() {
            bail!("fresh absolute native owner receipt and bounded original timeout required");
        }
        tools.verify()?;
        if !receipt.parent().is_some_and(Path::is_dir) {
            bail!("native owner receipt parent must already exist");
        }
        // Reserve across every live, retiring and unresolved inspection in this
        // native process. A poisoned or abandoned generation never starts over.
        let mut shared = lane().lock().map_err(|_| anyhow::anyhow!("native owner lane lost"))?;
        if shared.fenced || shared.occupied == INSPECTION_CAPACITY {
            bail!("native owner capacity unavailable or unresolved");
        }
        shared.occupied += 1;
        drop(shared);
        Ok(Self { end: start + Duration::from_millis(timeout_ms), timeout_ms,
            receipt, tools, commands: Vec::new(), pending: None, failed: false, finished: false, observer: None })
    }

    pub fn tools(&self) -> &Tools { &self.tools }

    pub fn observe(&mut self, observer: mpsc::SyncSender<Event>) -> Result<()> {
        if self.pending.is_some() || !self.commands.is_empty() || self.observer.is_some() {
            bail!("native diagnostic sink is fixed before acquisition");
        }
        self.observer = Some(observer);
        Ok(())
    }

    pub fn command(&self, tool: &Tool) -> Result<Command> {
        if self.failed || self.pending.is_some() || Instant::now() >= self.end {
            bail!("native inspection cannot admit another command");
        }
        self.tools.verify()?;
        tool.verify()?;
        let mut command = Command::new(&tool.path);
        command.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
        command.env("CARGO", &self.tools.cargo.path)
            .env("RUSTC", &self.tools.rustc.path)
            .env("RUSTDOC", &self.tools.rustdoc.path)
            .env("RUSTUP_AUTO_INSTALL", "0")
            .env_remove("RUSTUP_TOOLCHAIN")
            .env_remove("RUSTC_WRAPPER")
            .env_remove("RUSTC_WORKSPACE_WRAPPER");
        Ok(command)
    }

    pub fn run(&mut self, command: Command, tool: &Tool) -> Result<Output> {
        if self.failed || self.pending.is_some() || self.commands.len() >= COMMAND_LIMIT
            || Instant::now() >= self.end
        {
            self.failed = true;
            bail!("native inspection original end or cumulative command bound reached");
        }
        tool.verify()?;
        if command.get_program() != tool.path.as_os_str() {
            bail!("command does not use its selected native executable");
        }
        let ordinal = self.commands.len();
        let end = self.end;
        let timeout_ms = self.timeout_ms;
        let tools = self.tools.clone();
        let scope = self.receipt.with_extension(format!("scope-{ordinal}.input.json"));
        let observer = self.observer.clone();
        let (notify, completed) = mpsc::sync_channel(1);
        // Record the intent before scheduling the only worker that may acquire
        // this child. Failure to create a thread has acquired no native child.
        let worker = thread::Builder::new().name("observer-command".into()).spawn(move || {
            let result = execute_scope(command, end, timeout_ms, tools, scope, observer);
            let _ = notify.send(());
            result
        })?;
        self.pending = Some(Pending { ordinal, program: tool.clone(), worker });
        if completed.recv_timeout(self.end.saturating_duration_since(Instant::now())).is_err() {
            self.failed = true;
            bail!("native command original deadline; original owner retained");
        }
        let result = self.join_pending()?;
        if Instant::now() >= self.end || !result.retired {
            self.failed = true;
            bail!("native command late or unresolved completion");
        }
        match result.output {
            Some(output) => {
                if !output.status.success() { self.failed = true; }
                Ok(output)
            }
            None => { self.failed = true; bail!("native command failed before a complete output"); }
        }
    }

    fn join_pending(&mut self) -> Result<Completion> {
        let pending = self.pending.take().context("native owner missing original worker")?;
        let result = pending.worker.join();
        let mut completion = match result {
            Ok(result) => result,
            Err(_) => Completion { output: None, retired: false,
                record: json!({"state":"owner_failed", "os_pid":null,
                    "spawn_completed":false, "root_exit_observed":false,
                    "exit_code":null, "stdout":null, "stderr":null}) },
        };
        let identity_verified=pending.program.verify().is_ok();
        if !identity_verified {
            completion.retired = false;
            completion.output = None;
        }
        completion.record["executable_identity_verified"]=json!(identity_verified);
        completion.record["ordinal"] = json!(pending.ordinal);
        completion.record["executable_sha256"] = json!(pending.program.sha256);
        completion.record["worker_joined"] = json!(true);
        completion.record["retired"] = json!(completion.retired);
        completion.record["descendant_cessation"] = json!(if !completion.retired {
            "unresolved"
        } else if completion.record["os_pid"].is_null() && completion.record["state"]=="not_acquired" {
            "not_acquired"
        } else if completion.record["scope"]["original_scope_observed"]==true {
            "original_scope_observed"
        } else { "unresolved" });
        self.commands.push(completion.record.clone());
        Ok(completion)
    }

    pub fn finish(&mut self) -> Result<()> {
        if self.finished { return Ok(()); }
        // This may remain held if the original spawn, wait or inherited pipe
        // has not returned. A logical timeout never detaches those resources.
        if self.pending.is_some() { let _ = self.join_pending()?; }
        let retired = self.commands.iter().all(|record| record["retired"] == true);
        let record = json!({"schema":"snakebridge.observer.native-owner/1",
            "owner_pid":std::process::id(), "original_timeout_ms":self.timeout_ms,
            "state":if retired {"retired"} else {"unresolved"},
            "logical_success":!self.failed && Instant::now() < self.end,
            "capacity":INSPECTION_CAPACITY, "commands":self.commands,
            "tools":{"cargo":self.tools.cargo.sha256,
                "rustc":self.tools.rustc.sha256,"rustdoc":self.tools.rustdoc.sha256,
                "python":self.tools.python.sha256,"native-owner":self.tools.native_owner.sha256}});
        let bytes = serde_json::to_vec(&record)?;
        if bytes.len() > 1_048_576 { bail!("native owner receipt limit"); }
        let mut file = OpenOptions::new().write(true).create_new(true).open(&self.receipt)?;
        file.write_all(&bytes)?;
        file.sync_all()?;
        let mut shared = lane().lock().map_err(|_| anyhow::anyhow!("native owner lane lost"))?;
        if retired { shared.occupied -= 1; } else { shared.fenced = true; }
        self.finished = true;
        if retired { Ok(()) } else { bail!("native observer retains unresolved original command") }
    }
}

impl Drop for Owner {
    fn drop(&mut self) {
        if !self.finished && self.finish().is_err() {
            if let Ok(mut shared) = lane().lock() { shared.fenced = true; }
        }
    }
}

fn execute_scope(command: Command, end: Instant, timeout_ms: u64, tools: Tools, input_path: PathBuf,
    observer: Option<mpsc::SyncSender<Event>>) -> Completion {
    let prepared = scope_receipt::prepare(&command, &tools, timeout_ms, &input_path);
    let mut input = match prepared {
        Ok(input) => input,
        Err(_) => return Completion { output:None, retired:true,
            record:scope_receipt::unacquired(&command, None) },
    };
    if Instant::now() >= end {
        return Completion { output:None, retired:true, record:scope_receipt::unacquired(&command, None) };
    }
    // A fixed, non-spawning probe observes Python's actual native monotonic
    // clock. Subtract all time already consumed from the original Rust end;
    // this translation may shorten that end but cannot renew it.
    let mut clock_command = Command::new(&tools.python.path);
    clock_command.args(["-I", "-S", "-B", "-c", scope_receipt::CLOCK])
        .stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
    let clock = execute(clock_command, end, true, None);
    if !clock.retired { hold_unresolved((clock, command, tools)); }
    let sample = clock.output.as_ref().filter(|output| output.status.success())
        .and_then(|output| std::str::from_utf8(&output.stdout).ok())
        .filter(|text| text.ends_with('\n') && text.len() <= 40)
        .and_then(|text| text.strip_suffix('\n'))
        .and_then(|text| text.split_once(' '))
        .and_then(|(pid,time)| Some((pid.parse::<u64>().ok()?,time.parse::<u64>().ok()?)));
    let Some((clock_pid,sample)) = sample else {
        // A failed or unrecognized clock may have been a redirector. The
        // selected image's original child identity remains unresolved.
        hold_unresolved((clock,command,tools));
    };
    if clock.record["os_pid"]!=clock_pid { hold_unresolved((clock,command,tools)); }
    let remaining = u64::try_from(end.saturating_duration_since(Instant::now()).as_nanos()).unwrap_or(0);
    let Some(ending) = sample.checked_add(remaining).filter(|value| *value < i64::MAX as u64) else {
        return Completion { output:None, retired:true,
            record:scope_receipt::unacquired(&command, Some(clock.record)) };
    };
    input["original_end_monotonic_ns"] = json!(ending);
    let input_sha = match scope_receipt::write_input(&input_path, &input) {
        Ok(hash) => hash,
        Err(_) => return Completion { output:None, retired:true,
            record:scope_receipt::unacquired(&command, Some(clock.record)) },
    };
    if tools.verify().is_err() {
        return Completion { output:None, retired:true,
            record:scope_receipt::unacquired(&command, Some(clock.record)) };
    }
    let mut helper = Command::new(&tools.python.path);
    helper.args(["-I", "-S", "-B"]).arg(&tools.native_owner.path).arg(&input_path)
        .stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
    // A logical caller expiry never kills this original scope owner. It must
    // observe the exact root, every descendant, both readers and native Job or
    // subreaper scope itself, including failed native termination requests.
    let helper = execute(helper, end, false, observer.clone());
    if !helper.retired || helper.record["os_pid"].is_null() {
        hold_unresolved((helper, clock, command, tools, input));
    }
    let verified = scope_receipt::verify(&input_path, &input_sha, &input, &helper.record, &clock.record);
    let (mut record, output) = match verified {
        Ok(result) => result,
        Err(error) => hold_unresolved((helper, clock, command, tools, input, error)),
    };
    if tools.verify().is_err() { hold_unresolved((helper, clock, command, tools, input, record)); }
    if let Some(pid) = record["os_pid"].as_u64().and_then(|pid| u32::try_from(pid).ok()) {
        event(&observer, Event::Retired(pid));
    }
    record["retired"] = json!(true);
    Completion { output, record, retired:true }
}

fn execute(mut command: Command, end: Instant, kill_on_deadline: bool,
    observer: Option<mpsc::SyncSender<Event>>) -> Completion {
    if Instant::now() >= end { return spawn_failed("expired_before_spawn"); }
    // Create both finite reader owners before a child can exist. A thread
    // allocation failure cannot drop an acquired pipe or unobserved child.
    let (out_tx, stdout) = match reader::<std::process::ChildStdout>("observer-stdout", observer) {
        Ok(reader) => reader,
        Err(_) => return spawn_failed("spawn_failed"),
    };
    let (err_tx, stderr) = match reader::<std::process::ChildStderr>("observer-stderr", None) {
        Ok(reader) => reader,
        Err(_) => {
            drop(out_tx);
            let _ = stdout.join();
            return spawn_failed("spawn_failed");
        }
    };
    let mut child = match command.spawn() {
        Ok(child) => child,
        Err(error) => hold_unresolved((command, error, out_tx, err_tx, stdout, stderr)),
    };
    let pid = child.id();
    let out = match child.stdout.take() { Some(stream) => stream,
        None => hold_unresolved((child, out_tx, err_tx, stdout, stderr)) };
    let err = match child.stderr.take() { Some(stream) => stream,
        None => hold_unresolved((child, out, out_tx, err_tx, stdout, stderr)) };
    if let Err(stream) = out_tx.send(out) {
        hold_unresolved((child, stream, err, err_tx, stdout, stderr));
    }
    if let Err(stream) = err_tx.send(err) {
        hold_unresolved((child, stream, stdout, stderr));
    }
    let mut state = "exited";
    let status = match child.wait_timeout(end.saturating_duration_since(Instant::now())) {
        Ok(Some(status)) => Some(status),
        Ok(None) | Err(_) => {
            state = "deadline_or_wait_failed";
            // An accepted kill is not retirement. Keep the original Child and
            // both channel workers until the exact wait/join observations.
            if kill_on_deadline { let _ = child.kill(); }
            match child.wait() {
                Ok(status) => Some(status),
                Err(_) => hold_unresolved((child, stdout, stderr)),
            }
        }
    };
    let stdout = stdout.join().ok().flatten();
    let stderr = stderr.join().ok().flatten();
    let retired = status.is_some() && stdout.as_ref().is_some_and(|c| c.eof)
        && stderr.as_ref().is_some_and(|c| c.eof);
    let limited = stdout.as_ref().is_some_and(|c| c.exceeded)
        || stderr.as_ref().is_some_and(|c| c.exceeded);
    if limited { state = "output_limit"; }
    let record = json!({"state":state,"os_pid":pid,"spawn_completed":true,
        "root_exit_observed":status.is_some(),"exit_code":status.as_ref().and_then(ExitStatus::code),
        "stdout":channel_record(stdout.as_ref()),"stderr":channel_record(stderr.as_ref())});
    let output = match (status, stdout, stderr) {
        (Some(status), Some(stdout), Some(stderr)) if retired && !limited && state == "exited" =>
            Some(Output { status, stdout:stdout.bytes, stderr:stderr.bytes }),
        _ => None,
    };
    Completion { output, record, retired }
}

fn reader<T: Read + Send + 'static>(name: &str, observer: Option<mpsc::SyncSender<Event>>)
    -> std::io::Result<(mpsc::SyncSender<T>, JoinHandle<Option<Channel>>)>
{
    let (send, receive) = mpsc::sync_channel(1);
    let worker = thread::Builder::new().name(name.into()).spawn(move || {
        receive.recv().ok().map(|stream| drain(stream, observer))
    })?;
    Ok((send, worker))
}

// A failed wait/read is uncertainty, not disposal. Keep the original resources
// in their original charged worker. No next command, replacement reader, retry
// timer, debt eviction or falsely retired receipt is admitted from this state.
fn hold_unresolved<T>(owned: T) -> ! {
    loop {
        std::hint::black_box(&owned);
        thread::park();
    }
}

fn event(observer: &Option<mpsc::SyncSender<Event>>, value: Event) {
    if let Some(observer) = observer { let _ = observer.try_send(value); }
}

fn spawn_failed(state: &str) -> Completion {
    Completion { output:None, retired:true,
        record:json!({"state":state,"os_pid":null,"spawn_completed":true,
            "root_exit_observed":false,"exit_code":null,"stdout":null,"stderr":null}) }
}

fn drain(mut reader: impl Read, observer: Option<mpsc::SyncSender<Event>>) -> Channel {
    let mut bytes = Vec::new();
    let mut hasher = Sha256::new();
    let mut observed_bytes = 0u64;
    let mut buffer = [0u8; 16_384];
    let mut exceeded = false;
    let mut event_line = Vec::new();
    let eof = loop {
        match reader.read(&mut buffer) {
            Ok(0) => break true,
            Ok(count) => {
                observed_bytes = observed_bytes.saturating_add(count as u64);
                hasher.update(&buffer[..count]);
                if observer.is_some() {
                    for byte in &buffer[..count] {
                        if *byte == b'\n' {
                            if let Ok(value) = scope_receipt::json(&event_line) {
                                if value.as_object().is_some_and(|map| map.len() == 2) {
                                    if let Some(pid) = value["os_pid"].as_u64().and_then(|pid| u32::try_from(pid).ok()) {
                                        match value["event"].as_str() {
                                            Some("acquired") => event(&observer, Event::Acquired(pid)),
                                            Some("root_exit") => event(&observer, Event::RootExit(pid)),
                                            // Retirement is emitted only after strict receipt validation.
                                            _ => (),
                                        }
                                    }
                                }
                            }
                            event_line.clear();
                        } else if event_line.len() <= 256 { event_line.push(*byte); }
                    }
                }
                let accepted = (CHANNEL_LIMIT - bytes.len()).min(count);
                bytes.extend_from_slice(&buffer[..accepted]);
                exceeded |= accepted != count;
                // Keep draining the original channel without retaining more
                // bytes. A full application channel cannot hide its own EOF.
            }
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => hold_unresolved((reader, bytes, hasher, buffer)),
        }
    };
    Channel { bytes, eof, exceeded, sha256:format!("{:x}",hasher.finalize()), observed_bytes }
}

fn channel_record(channel: Option<&Channel>) -> Value {
    channel.map_or(Value::Null, |channel| json!({"eof":channel.eof,"reader_joined":true,
        "limit":CHANNEL_LIMIT,"retained_bytes":channel.bytes.len(),"observed_bytes":channel.observed_bytes,
        "output_limit":channel.exceeded,"sha256":channel.sha256}))
}

pub fn hash_file(path: &Path) -> Result<String> {
    let metadata = fs::symlink_metadata(path)?;
    if !metadata.is_file() || metadata.len() == 0 || metadata.len() > 536_870_912 {
        bail!("native executable must be a bounded regular file");
    }
    let mut input = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buffer = [0u8; 65_536];
    let mut count = 0u64;
    loop {
        let read = input.read(&mut buffer)?;
        if read == 0 { break; }
        count += read as u64;
        if count > 536_870_912 { bail!("native executable grew during inspection"); }
        hasher.update(&buffer[..read]);
    }
    if count != metadata.len() { bail!("native executable changed during inspection"); }
    Ok(format!("{:x}", hasher.finalize()))
}
