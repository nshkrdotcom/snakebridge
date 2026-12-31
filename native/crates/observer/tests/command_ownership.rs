//! Native causal owner history. The same isolated test executable is its child
//! fixture, on Linux and Windows and on both supported architectures. No shell,
//! PATH discovery, sleeps or skipped positive branch is used.
use snakebridge_rust_observer::command_owner::{hash_file, Event, Owner, Tool, Tools};
use std::{
    env, fs,
    io::{Read, Write},
    net::{TcpListener, TcpStream},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    sync::mpsc,
    thread,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

const WATCHDOG: Duration = Duration::from_secs(30);

fn main() {
    let args: Vec<_> = env::args().skip(1).collect();
    if args.first().is_some_and(|arg| arg == "--fixture") {
        fixture(&args[1], &args[2]);
        return;
    }
    let root = env::temp_dir().join(format!("snakebridge-native-owner-{}-{}", std::process::id(),
        SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()));
    fs::create_dir(&root).unwrap();
    ordinary(&root);
    inherited_pipe_after_root_exit(&root);
    closed_output_descendant_after_root_exit(&root);
    timeout_retains_original(&root);
    separately_bounded_output(&root);
    cumulative_capacity(&root);
    fs::remove_dir_all(root).unwrap();
    println!("6 native command ownership histories, 0 failures, 0 skipped");
}

fn fixture(mode: &str, address: &str) {
    if mode == "output" {
        let bytes = [b'x'; 16_384];
        for _ in 0..513 { std::io::stdout().write_all(&bytes).unwrap(); }
        for _ in 0..513 { std::io::stderr().write_all(&bytes).unwrap(); }
        return;
    }
    let mut stream = TcpStream::connect(address).unwrap();
    stream.set_read_timeout(Some(WATCHDOG)).unwrap();
    match mode {
        "descendant" => {
            stream.write_all(b"D").unwrap();
            let mut release = [0];
            stream.read_exact(&mut release).unwrap();
            assert_eq!(release, *b"R");
            std::io::stdout().write_all(b"descendant-released").unwrap();
        }
        "inherit" | "closed" => {
            stream.write_all(b"H").unwrap();
            let mut command=Command::new(env::current_exe().unwrap());
            command.args(["--fixture", "descendant", address]).stdin(Stdio::null());
            if mode=="closed" { command.stdout(Stdio::null()).stderr(Stdio::null()); }
            else { command.stdout(Stdio::inherit()).stderr(Stdio::inherit()); }
            #[cfg(unix)] { use std::os::unix::process::CommandExt;command.process_group(0); }
            let child=command.spawn().unwrap();
            stream.write_all(&child.id().to_le_bytes()).unwrap();
            let mut release=[0];stream.read_exact(&mut release).unwrap();assert_eq!(release,*b"X");
            // Deliberately exit this helper while a named descendant retains
            // its original inherited output. The test cannot retire on helper
            // exit; it releases and observes the pipe owner independently.
        }
        "held" => {
            stream.write_all(b"H").unwrap();
            let mut release = [0];
            stream.read_exact(&mut release).unwrap();
            assert_eq!(release, *b"R");
            std::io::stdout().write_all(b"out").unwrap();
            std::io::stderr().write_all(b"err").unwrap();
        }
        _ => panic!("unknown fixture mode"),
    }
}

fn tools() -> Tools {
    let path = fs::canonicalize(env::current_exe().unwrap()).unwrap();
    let tool = Tool::checked(path.clone(), hash_file(&path).unwrap()).unwrap();
    let selected=|name:&str| Tool::checked(PathBuf::from(env::var(name).expect("selected native fixture tool")),
        env::var(format!("{name}_SHA256")).expect("selected native fixture tool hash")).unwrap();
    Tools { cargo:tool.clone(), rustc:tool.clone(), rustdoc:tool,
        python:selected("SNAKEBRIDGE_NATIVE_PYTHON"),native_owner:selected("SNAKEBRIDGE_NATIVE_SCOPE") }
}

struct Running {
    events: mpsc::Receiver<Event>,
    logical: mpsc::Receiver<Result<(Vec<u8>, Vec<u8>), String>>,
    joined: mpsc::Receiver<()>,
    worker: thread::JoinHandle<()>,
    receipt: PathBuf,
}

fn start(root: &Path, name: &str, mode: &str, address: &str, timeout: u64) -> Running {
    let receipt = root.join(format!("{name}.json"));
    let mut owner = Owner::new(tools(), timeout, receipt.clone()).unwrap();
    let (events, observed) = mpsc::sync_channel(16);
    owner.observe(events).unwrap();
    let tool = owner.tools().cargo.clone();
    let mut command = owner.command(&tool).unwrap();
    command.args(["--fixture", mode, address]);
    let (logical, returned) = mpsc::sync_channel(1);
    let (done, joined) = mpsc::sync_channel(1);
    let worker = thread::spawn(move || {
        let result = owner.run(command, &tool);
        let failed = result.is_err();
        logical.send(result.map(|output| {
            assert!(output.status.success());
            (output.stdout,output.stderr)
        }).map_err(|error| format!("{error:#}"))).unwrap();
        if failed { assert!(owner.command(&tool).is_err(), "failed original admits another command"); }
        owner.finish().unwrap();
        done.send(()).unwrap();
    });
    Running { events:observed,logical:returned,joined,worker,receipt }
}

fn listener() -> TcpListener { TcpListener::bind(("127.0.0.1", 0)).unwrap() }
fn accepted(listener: &TcpListener, expected: u8) -> TcpStream {
    let original=listener.try_clone().unwrap();
    let (send,receive)=mpsc::sync_channel(1);
    let worker=thread::spawn(move||{send.send(original.accept()).unwrap();});
    let (mut stream, _) = receive.recv_timeout(WATCHDOG).expect("original fixture accept watchdog").unwrap();
    worker.join().unwrap();
    stream.set_read_timeout(Some(WATCHDOG)).unwrap();
    stream.set_write_timeout(Some(WATCHDOG)).unwrap();
    let mut entered = [0];
    stream.read_exact(&mut entered).unwrap();
    assert_eq!(entered[0], expected);
    stream
}
fn event(running: &Running) -> Event { running.events.recv_timeout(WATCHDOG).unwrap() }
fn finish(running: Running) -> serde_json::Value {
    running.joined.recv_timeout(WATCHDOG).unwrap();
    running.worker.join().unwrap();
    serde_json::from_slice(&fs::read(running.receipt).unwrap()).unwrap()
}

fn ordinary(root: &Path) {
    let listener = listener();
    let running = start(root,"ordinary","held",&listener.local_addr().unwrap().to_string(),20_000);
    let mut child = accepted(&listener, b'H');
    let pid = match event(&running) { Event::Acquired(pid) => pid, other => panic!("{other:?}") };
    child.write_all(b"R").unwrap();
    assert_eq!(event(&running),Event::RootExit(pid));
    assert_eq!(event(&running),Event::Retired(pid));
    let (stdout,stderr) = running.logical.recv_timeout(WATCHDOG).unwrap().unwrap();
    assert_eq!(stdout,b"out"); assert_eq!(stderr,b"err");
    let record = finish(running);
    assert_eq!(record["state"],"retired");
    assert_eq!(record["commands"][0]["os_pid"],pid);
    assert_eq!(record["commands"][0]["descendant_cessation"],"original_scope_observed");
    assert!(record["commands"][0]["target"]["wait_observed"].as_bool().unwrap());
    assert_ne!(record["commands"][0]["target"]["os_pid"],record["commands"][0]["os_pid"]);
}

fn inherited_pipe_after_root_exit(root: &Path) {
    let listener = listener();
    let running = start(root,"inherited","inherit",&listener.local_addr().unwrap().to_string(),20_000);
    let mut helper = accepted(&listener,b'H');
    let mut child_pid = [0;4]; helper.read_exact(&mut child_pid).unwrap();
    let mut descendant = accepted(&listener,b'D');
    assert!(u32::from_le_bytes(child_pid)>0);
    let pid = match event(&running) { Event::Acquired(pid) => pid, other => panic!("{other:?}") };
    helper.write_all(b"X").unwrap();
    assert_eq!(event(&running),Event::RootExit(pid));
    if cfg!(windows) {
        let mut closed=[0];assert_eq!(descendant.read(&mut closed).unwrap(),0,"original Job descendant still alive");
    } else {
        assert!(matches!(running.logical.try_recv(),Err(mpsc::TryRecvError::Empty)),
            "helper exit discharged still-open original pipe");
        assert!(!running.receipt.exists(),"receipt published before original readers joined");
        descendant.write_all(b"R").unwrap();
    }
    assert_eq!(event(&running),Event::Retired(pid));
    let (stdout,_) = running.logical.recv_timeout(WATCHDOG).unwrap().unwrap();
    if cfg!(windows) { assert!(stdout.is_empty()); } else { assert_eq!(stdout,b"descendant-released"); }
    let record = finish(running);
    assert_eq!(record["commands"][0]["stdout"]["eof"],true);
    assert_eq!(record["commands"][0]["stdout"]["reader_joined"],true);
}

fn closed_output_descendant_after_root_exit(root:&Path) {
    let listener=listener();
    let running=start(root,"closed-descendant","closed",&listener.local_addr().unwrap().to_string(),20_000);
    let mut helper=accepted(&listener,b'H');
    let mut child_pid=[0;4];helper.read_exact(&mut child_pid).unwrap();
    let mut descendant=accepted(&listener,b'D');
    assert!(u32::from_le_bytes(child_pid)>0);
    let pid=match event(&running){Event::Acquired(pid)=>pid,other=>panic!("{other:?}")};
    helper.write_all(b"X").unwrap();
    assert_eq!(event(&running),Event::RootExit(pid));
    if cfg!(windows) {
        let mut closed=[0];assert_eq!(descendant.read(&mut closed).unwrap(),0,"non-breakaway Job descendant remains live");
    } else {
        assert!(matches!(running.logical.try_recv(),Err(mpsc::TryRecvError::Empty)),"closed-output compiler descendant escaped original ownership");
        assert!(!running.receipt.exists());
        descendant.write_all(b"R").unwrap();
    }
    assert_eq!(event(&running),Event::Retired(pid));
    let (stdout,stderr)=running.logical.recv_timeout(WATCHDOG).unwrap().unwrap();
    assert!(stdout.is_empty() && stderr.is_empty());
    let record=finish(running);
    let scope=&record["commands"][0]["scope"];
    assert_eq!(scope["original_scope_observed"],true);
    if cfg!(windows) { assert_eq!(scope["active_processes"],0);assert!(scope["total_processes"].as_u64().unwrap()>=3); }
    else { assert_eq!(scope["no_remaining_children"],true);assert!(scope["adopted_waits"].as_u64().unwrap()>=1); }
}

fn timeout_retains_original(root: &Path) {
    let listener = listener();
    let running = start(root,"timeout","held",&listener.local_addr().unwrap().to_string(),5_000);
    let _held = accepted(&listener,b'H');
    let pid = match event(&running) { Event::Acquired(pid) => pid, other => panic!("{other:?}") };
    assert!(running.logical.recv_timeout(WATCHDOG).unwrap().is_err());
    // The product's original deadline causes a real kill attempt and exact
    // root wait. It is not a sleep used to guess that native work stopped.
    assert_eq!(event(&running),Event::RootExit(pid));
    assert_eq!(event(&running),Event::Retired(pid));
    let record = finish(running);
    assert_eq!(record["logical_success"],false);
    assert_eq!(record["commands"][0]["root_exit_observed"],true);
}

fn separately_bounded_output(root: &Path) {
    let running = start(root,"output","output","unused",20_000);
    assert!(running.logical.recv_timeout(WATCHDOG).unwrap().is_err());
    let record = finish(running);
    for channel in ["stdout","stderr"] {
        assert_eq!(record["commands"][0][channel]["retained_bytes"],8_388_608);
        assert_eq!(record["commands"][0][channel]["output_limit"],true);
        assert_eq!(record["commands"][0][channel]["eof"],true);
    }
}

fn cumulative_capacity(root: &Path) {
    let listener = listener();
    let address = listener.local_addr().unwrap().to_string();
    let mut live = Vec::new();
    for index in 0..4 {
        let running = start(root,&format!("capacity-{index}"),"held",&address,20_000);
        let stream = accepted(&listener,b'H');
        assert!(matches!(event(&running),Event::Acquired(_)));
        live.push((running,stream));
    }
    assert!(Owner::new(tools(),20_000,root.join("refused.json")).is_err());
    assert!(!root.join("refused.json").exists());
    for (running,mut stream) in live {
        stream.write_all(b"R").unwrap();
        running.logical.recv_timeout(WATCHDOG).unwrap().unwrap();
        assert_eq!(finish(running)["state"],"retired");
    }
    let mut next = Owner::new(tools(),20_000,root.join("after-original-retirement.json")).unwrap();
    next.finish().unwrap();
}
