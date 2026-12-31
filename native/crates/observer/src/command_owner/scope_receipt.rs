//! Closed native scope protocol. These observations are checked by the actual
//! charged worker before it can admit a later Cargo/rustc/rustdoc command.
use super::{Output, Tools, CHANNEL_LIMIT};
use anyhow::{bail, ensure, Context, Result};
use serde::{de::{MapAccess, SeqAccess, Visitor}, Deserialize, Deserializer};
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};
use std::{collections::BTreeSet, fmt, fs::{self, OpenOptions}, io::{Read, Write}, path::{Path, PathBuf}, process::{Command, ExitStatus}};

pub(super) const CLOCK: &str = "import os,time;os.write(1,(str(os.getpid())+' '+str(time.monotonic_ns())+'\\n').encode('ascii'))";

struct Closed(Value);
impl<'de> Deserialize<'de> for Closed {
    fn deserialize<D: Deserializer<'de>>(source: D) -> std::result::Result<Self, D::Error> {
        struct Strict;
        impl<'de> Visitor<'de> for Strict {
            type Value = Closed;
            fn expecting(&self, out: &mut fmt::Formatter) -> fmt::Result { out.write_str("closed JSON value") }
            fn visit_bool<E: serde::de::Error>(self, value: bool) -> std::result::Result<Closed,E> { Ok(Closed(json!(value))) }
            fn visit_i64<E: serde::de::Error>(self, value: i64) -> std::result::Result<Closed,E> { Ok(Closed(json!(value))) }
            fn visit_u64<E: serde::de::Error>(self, value: u64) -> std::result::Result<Closed,E> { Ok(Closed(json!(value))) }
            fn visit_str<E: serde::de::Error>(self, value: &str) -> std::result::Result<Closed,E> { Ok(Closed(json!(value))) }
            fn visit_string<E: serde::de::Error>(self, value: String) -> std::result::Result<Closed,E> { Ok(Closed(json!(value))) }
            fn visit_unit<E: serde::de::Error>(self) -> std::result::Result<Closed,E> { Ok(Closed(Value::Null)) }
            fn visit_none<E: serde::de::Error>(self) -> std::result::Result<Closed,E> { Ok(Closed(Value::Null)) }
            fn visit_seq<A: SeqAccess<'de>>(self, mut values: A) -> std::result::Result<Closed,A::Error> {
                let mut result=Vec::new();
                while let Some(Closed(value))=values.next_element()? { result.push(value); }
                Ok(Closed(Value::Array(result)))
            }
            fn visit_map<A: MapAccess<'de>>(self, mut values: A) -> std::result::Result<Closed,A::Error> {
                let mut result=Map::new();
                while let Some((key,Closed(value)))=values.next_entry::<String,Closed>()? {
                    if result.insert(key,value).is_some() { return Err(serde::de::Error::custom("duplicate JSON key")); }
                }
                Ok(Closed(Value::Object(result)))
            }
        }
        source.deserialize_any(Strict)
    }
}

pub(super) fn json(bytes: &[u8]) -> Result<Value> {
    let mut decoder=serde_json::Deserializer::from_slice(bytes);
    let Closed(value)=Closed::deserialize(&mut decoder)?;
    decoder.end()?;
    Ok(value)
}
fn sha(bytes: &[u8]) -> String { format!("{:x}",Sha256::digest(bytes)) }
fn text(value: &Value) -> Result<&str> { value.as_str().context("required string") }
fn path(value: &Value) -> Result<PathBuf> {
    let value=text(value)?;
    ensure!(value.len()<=4096 && Path::new(value).is_absolute(),"absolute bounded native route");
    Ok(PathBuf::from(value))
}
fn exact(value: &Value, keys: &[&str]) -> Result<()> {
    let value=value.as_object().context("closed native object")?;
    ensure!(value.keys().map(String::as_str).collect::<BTreeSet<_>>()==keys.iter().copied().collect(),"closed native keys");
    Ok(())
}
fn digest(value: &Value) -> Result<()> {
    let value=text(value)?;
    ensure!(value.len()==64 && value.bytes().all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte)),"digest");
    Ok(())
}
fn read(path: &Path, maximum: usize) -> Result<Vec<u8>> {
    let before=fs::symlink_metadata(path)?;
    ensure!(before.is_file() && before.len()<=maximum as u64,"bounded regular native artifact");
    let mut bytes=Vec::new();
    fs::File::open(path)?.take(maximum as u64+1).read_to_end(&mut bytes)?;
    ensure!(bytes.len() as u64==before.len(),"native artifact changed");
    Ok(bytes)
}
fn pin(path: &Path, maximum: usize) -> Result<Value> {
    let bytes=read(path,maximum)?;
    Ok(json!({"path":path,"sha256":sha(&bytes)}))
}
fn route(value: &Path) -> Result<&str> { value.to_str().context("UTF-8 selected native route") }

pub(super) fn prepare(command: &Command, tools: &Tools, timeout: u64, input: &Path) -> Result<Value> {
    tools.verify()?;
    let program=Path::new(command.get_program());
    let args=command.get_args().map(|value| value.to_str().context("UTF-8 argument").map(str::to_owned)).collect::<Result<Vec<_>>>()?;
    ensure!(args.len()<=255 && args.iter().all(|arg|arg.len()<=32768 && !arg.contains('\0')),"native argv bound");
    let mut environment=Map::new();
    for (key,value) in command.get_envs() {
        let key=key.to_str().context("UTF-8 environment key")?;
        ensure!(key.len()<=128 && !key.is_empty() && !key.contains(['\0','=']) && !key.eq_ignore_ascii_case("__PYVENV_LAUNCHER__"),"native environment key");
        let value=value.map(|value|value.to_str().context("UTF-8 environment value")).transpose()?;
        ensure!(value.is_none_or(|value|value.len()<=32768 && !value.contains('\0')),"native environment value");
        environment.insert(key.to_owned(),json!(value));
    }
    ensure!(environment.len()<=32,"native environment bound");
    let cwd=command.get_current_dir().map(Path::to_path_buf).unwrap_or(std::env::current_dir()?);
    ensure!(cwd.is_absolute() && cwd.is_dir(),"native original cwd");
    let output=input.with_extension("stdout");
    let error=input.with_extension("stderr");
    let receipt=input.with_extension("result.json");
    for path in [input,&output,&error,&receipt] { ensure!(path.is_absolute() && !path.exists(),"fresh native scope artifact"); }
    Ok(json!({"schema":"snake.native-scope.command/1","executable":{"path":route(program)?,"sha256":super::hash_file(program)?},
        "python":{"path":route(&tools.python.path)?,"sha256":tools.python.sha256},"args":args,"cwd":cwd,
        "environment":environment,"timeout_ms":timeout,"original_end_monotonic_ns":0,
        "stdout":output,"stderr":error,"receipt":receipt}))
}
pub(super) fn write_input(path: &Path, input: &Value) -> Result<String> {
    let bytes=serde_json::to_vec(input)?;
    ensure!(bytes.len()<=65536,"native input bound");
    let mut options=OpenOptions::new();options.write(true).create_new(true);
    #[cfg(unix)] { use std::os::unix::fs::OpenOptionsExt;options.mode(0o600); }
    let mut file=options.open(path)?;file.write_all(&bytes)?;file.sync_all()?;
    Ok(sha(&bytes))
}

pub(super) fn unacquired(command: &Command, clock: Option<Value>) -> Value {
    json!({"state":"not_acquired","os_pid":null,"root_exit_observed":false,"exit_code":null,
        "stdout":null,"stderr":null,"scope":null,"target":null,"retired":true,
        "executable":command.get_program().to_str(),"argv_sha256":null,"native_scope":null,"clock":clock})
}

fn argv_sha(input: &Value) -> Result<String> {
    let mut argv=vec![input["executable"]["path"].clone()];
    argv.extend(input["args"].as_array().context("native args")?.iter().cloned());
    let mut ascii=String::new();
    for character in serde_json::to_string(&argv)?.chars() {
        if u32::from(character)<0x7F { ascii.push(character); }
        else { for unit in character.encode_utf16(&mut [0;2]) { use std::fmt::Write;write!(ascii,"\\u{unit:04x}")?; } }
    }
    Ok(sha(ascii.as_bytes()))
}

pub(super) fn verify(input_path: &Path,input_sha: &str,input: &Value,helper: &Value,clock: &Value) -> Result<(Value,Option<Output>)> {
    ensure!(sha(&read(input_path,65536)?)==input_sha,"native input identity changed");
    let helper_pid=helper["os_pid"].as_u64().context("original helper PID")?;
    ensure!(helper_pid>0 && helper["root_exit_observed"]==true,"original helper root wait");
    for channel in ["stdout","stderr"] { channel_shape(&helper[channel])?; }
    let result_path=path(&input["receipt"])?;
    let result_bytes=read(&result_path,262144)?;
    let result=json(&result_bytes)?;
    exact(&result,&["schema","state","failure","input_sha256","owner_pid","python","original_timeout_ms","original_end_monotonic_ns","ownership","stdout","stderr"])?;
    ensure!(result["schema"]=="snake.native-scope.result/1" && result["input_sha256"]==input_sha && result["owner_pid"]==helper_pid,"original scope result identity");
    ensure!(result["python"]==input["python"] && result["original_timeout_ms"]==input["timeout_ms"] && result["original_end_monotonic_ns"]==input["original_end_monotonic_ns"],"original scope deadline/image");
    exact(&result["ownership"],&["path","sha256"])?;
    let owned_path=PathBuf::from(format!("{}.ownership.json",route(&result_path)?));
    ensure!(path(&result["ownership"]["path"])?==owned_path,"original ownership route");
    let owned_bytes=read(&owned_path,262144)?;
    ensure!(result["ownership"]["sha256"]==sha(&owned_bytes),"ownership content pin");
    let owned=json(&owned_bytes)?;
    exact(&owned,&["schema","owner_pid","capacity","original_timeout_ms","original_end_monotonic_ns","logical_success","state","tools","images","bootstrap","commands"])?;
    ensure!(owned["schema"]=="snakebridge.observer.python-owner/1" && owned["owner_pid"]==helper_pid && owned["capacity"]==1 && owned["state"]=="retired" && owned["logical_success"].is_boolean(),"original ownership authority");
    ensure!(owned["original_timeout_ms"]==input["timeout_ms"] && owned["original_end_monotonic_ns"]==input["original_end_monotonic_ns"],"original ownership end");
    let mut tools=Map::new();let mut images=Map::new();
    for name in ["python","executable"] {
        let selected=text(&input[name]["path"])?;
        tools.insert(selected.to_owned(),input[name]["sha256"].clone());
        images.insert(selected.to_owned(),json!({"path":selected,"sha256":input[name]["sha256"],"pyvenv_cfg":null}));
        ensure!(super::hash_file(Path::new(selected))?==text(&input[name]["sha256"] )?,"original selected tool changed");
    }
    ensure!(owned["tools"]==Value::Object(tools) && owned["images"]==Value::Object(images) && owned["bootstrap"]==input["python"],"original tool/image routes");
    let commands=owned["commands"].as_array().context("original command list")?;
    ensure!(commands.len()<=1,"one original target command");
    let mut record=if let Some(record)=commands.first() {
        exact(record,&["ordinal","executable","executable_sha256","argv_sha256","os_pid","state","root_exit_observed","exit_code","stdout","stderr","scope","target","retired"])?;
        ensure!(record["ordinal"]==0 && record["executable"]==input["executable"]["path"] && record["executable_sha256"]==input["executable"]["sha256"] && record["argv_sha256"]==argv_sha(input)? && record["retired"]==true,"original target command identity");
        if record["state"]=="not_acquired" {
            ensure!(record["os_pid"].is_null() && record["root_exit_observed"]==false && record["exit_code"].is_null() && record["stdout"].is_null() && record["stderr"].is_null() && record["target"].is_null(),"unacquired target");
            if !record["scope"].is_null() { scope(&record["scope"],false)?; }
        } else {
            ensure!(matches!(record["state"].as_str(),Some("exited"|"deadline"|"acquisition_or_io_failed"|"output_limit"|"executable_changed")),"target state");
            ensure!(record["os_pid"].as_u64().is_some_and(|pid|pid>0) && record["root_exit_observed"]==true && record["exit_code"].as_i64().is_some(),"original bootstrap wait");
            for channel in ["stdout","stderr"] { channel_shape(&record[channel])?; }
            scope(&record["scope"],true)?;
            if record["scope"]["assigned"]==false {
                ensure!(record["state"]=="acquisition_or_io_failed" && owned["logical_success"]==false,"failed original Job assignment");
            }
            if !record["target"].is_null() {
                let target=&record["target"];
                exact(target,&["os_pid","acquisition_sha256","wait_sha256","wait_observed","exit_code"])?;
                ensure!(target["os_pid"].as_u64().is_some_and(|pid|pid>0) && target["os_pid"]!=record["os_pid"],"original target PID");
                digest(&target["acquisition_sha256"])?;
                match target["wait_observed"].as_bool() {
                    Some(true)=>{
                        digest(&target["wait_sha256"])?;
                        let target_exit=target["exit_code"].as_i64().context("target wait code")?;
                        if record["state"]=="exited" {
                            ensure!(record["exit_code"]==if target_exit>=0 {target_exit} else {126},"original target/bootstrap exit mapping");
                        }
                    },
                    Some(false)=>ensure!(target["wait_sha256"].is_null() && target["exit_code"].is_null(),"unobserved target wait"),
                    None=>bail!("target wait observation"),
                }
            }
        }
        target_receipts(&owned_path,record)?;
        record.clone()
    } else {
        ensure!(owned["logical_success"]==false,"empty failed native command");
        json!({"ordinal":0,"executable":input["executable"]["path"],"executable_sha256":input["executable"]["sha256"],
            "argv_sha256":argv_sha(input)?,"os_pid":null,"state":"not_acquired","root_exit_observed":false,
            "exit_code":null,"stdout":null,"stderr":null,"scope":null,"target":null,"retired":true})
    };
    let output=match result["state"].as_str() {
        Some("exited")=>{
            ensure!(commands.len()==1 && result["failure"].is_null() && record["state"]=="exited" && record["target"]["wait_observed"]==true,"completed original target");
            let mut channels=Vec::new();
            for name in ["stdout","stderr"] {
                exact(&result[name],&["path","bytes","sha256"])?;
                ensure!(result[name]["path"]==input[name],"original output route");
                let bytes=read(&path(&input[name])?,CHANNEL_LIMIT)?;
                ensure!(result[name]["bytes"]==bytes.len() && result[name]["sha256"]==sha(&bytes),"original output pin");
                ensure!(record[name]["retained_bytes"]==bytes.len() && record[name]["observed_bytes"]==bytes.len() && record[name]["sha256"]==sha(&bytes) && record[name]["output_limit"]==false,"original output reader join");
                channels.push(bytes);
            }
            if owned["logical_success"]==true {
                ensure!(record["exit_code"]==0 && record["target"]["exit_code"]==0,"logical target success");
                Some(Output { status:status(0)?,stdout:channels.remove(0),stderr:channels.remove(0) })
            } else { None }
        },
        Some("failed")=>{
            ensure!(text(&result["failure"])?.len()<=128 && !text(&result["failure"])?.is_empty() && result["stdout"].is_null() && result["stderr"].is_null() && owned["logical_success"]==false,"failed physical retirement");None
        },
        _=>bail!("closed native scope result state"),
    };
    record["native_scope"]=json!({"input":{"path":input_path,"sha256":input_sha},"result":pin(&result_path,262144)?,
        "ownership":result["ownership"],"helper":helper});
    record["clock"]=clock.clone();
    Ok((record,output))
}

fn target_receipts(ownership:&Path,command:&Value)->Result<()> {
    let base=format!("{}.target-0",route(ownership)?);
    let acquired_path=PathBuf::from(format!("{base}.acquired.json"));
    let waited_path=PathBuf::from(format!("{base}.waited.json"));
    let absent=|path:&Path| matches!(fs::symlink_metadata(path),Err(error) if error.kind()==std::io::ErrorKind::NotFound);
    let target=&command["target"];
    if target.is_null() {
        ensure!(absent(&acquired_path) && absent(&waited_path),"unexpected original target receipt");
    } else {
        let bytes=read(&acquired_path,4096)?;
        ensure!(target["acquisition_sha256"]==sha(&bytes),"target acquisition content pin");
        let acquired=json(&bytes)?;
        exact(&acquired,&["schema","owner_pid","os_pid","argv_sha256"])?;
        ensure!(acquired["schema"]=="snake.native-target.acquired/1" && acquired["owner_pid"]==command["os_pid"] && acquired["os_pid"]==target["os_pid"] && acquired["argv_sha256"]==command["argv_sha256"],"original target acquisition join");
        if target["wait_observed"]==true {
            let bytes=read(&waited_path,4096)?;
            ensure!(target["wait_sha256"]==sha(&bytes),"target wait content pin");
            let waited=json(&bytes)?;
            exact(&waited,&["schema","owner_pid","os_pid","acquisition_sha256","exit_code"])?;
            ensure!(waited["schema"]=="snake.native-target.waited/1" && waited["owner_pid"]==command["os_pid"] && waited["os_pid"]==target["os_pid"] && waited["acquisition_sha256"]==target["acquisition_sha256"] && waited["exit_code"]==target["exit_code"],"original target wait join");
        } else { ensure!(absent(&waited_path),"unexpected original target wait"); }
    }
    Ok(())
}

fn channel_shape(channel:&Value)->Result<()> {
    exact(channel,&["eof","reader_joined","limit","retained_bytes","observed_bytes","output_limit","sha256"])?;
    ensure!(channel["eof"]==true && channel["reader_joined"]==true && channel["limit"]==CHANNEL_LIMIT,"original reader retirement");
    let retained=channel["retained_bytes"].as_u64().context("retained byte count")?;
    let observed=channel["observed_bytes"].as_u64().context("observed byte count")?;
    ensure!(retained<=CHANNEL_LIMIT as u64 && observed>=retained && channel["output_limit"]==(observed>CHANNEL_LIMIT as u64),"reader byte bounds");
    digest(&channel["sha256"])
}
fn scope(value:&Value,acquired:bool)->Result<()> {
    if cfg!(windows) {
        exact(value,&["kind","active_processes","total_processes","terminated_processes","assigned","original_scope_observed"])?;
        ensure!(value["kind"]=="windows_job" && value["active_processes"]==0 && value["original_scope_observed"]==true,"original Job empty");
        let total=value["total_processes"].as_u64().context("original Job total")?;
        let terminated=value["terminated_processes"].as_u64().context("original Job terminated")?;
        ensure!(terminated<=total,"original Job accounting");
        match value["assigned"].as_bool() {
            Some(true)=>ensure!(acquired && total>=1,"original assigned Job"),
            Some(false)=>ensure!(total==0 && terminated==0,"never assigned original Job"),
            None=>bail!("original Job assignment observation"),
        }
    } else {
        ensure!(cfg!(target_os="linux") && acquired,"native Linux scope");
        exact(value,&["kind","no_remaining_children","adopted_waits","adopted_waits_sha256","original_scope_observed"])?;
        ensure!(value["kind"]=="linux_subreaper" && value["no_remaining_children"]==true && value["original_scope_observed"]==true && value["adopted_waits"].as_u64().is_some(),"original subreaper ECHILD");
        digest(&value["adopted_waits_sha256"])?;
    }
    Ok(())
}
fn status(code:i64)->Result<ExitStatus> {
    #[cfg(unix)] {
        use std::os::unix::process::ExitStatusExt;
        let code=i32::try_from(code)?;
        Ok(ExitStatus::from_raw(if code<0 {-code} else {code.checked_shl(8).context("exit status bound")?}))
    }
    #[cfg(windows)] {
        use std::os::windows::process::ExitStatusExt;
        Ok(ExitStatus::from_raw(u32::try_from(code)?))
    }
}
