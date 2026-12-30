use serde::Deserialize;
use serde_json::{json, Map, Value};
use std::env;
use std::fs::{self, File};
use std::io::{self, BufRead, BufReader, BufWriter, Write};
use std::net::{IpAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const MAX_LINE: usize = 16 * 1024;
const MAX_CONNECTIONS: usize = 256;

#[derive(Deserialize)]
struct Config {
    servers: Vec<ServerConfig>,
}

#[derive(Deserialize)]
struct ServerConfig {
    username: String,
    password: String,
    #[serde(default)]
    name: String,
    #[serde(default, rename = "type")]
    kind: String,
    #[serde(default)]
    host: String,
    #[serde(default)]
    location: String,
    #[serde(default)]
    region: String,
    #[serde(default)]
    disabled: bool,
}

struct Server {
    config: ServerConfig,
    connected: bool,
    ipv4: bool,
    stats: Map<String, Value>,
}

fn line(reader: &mut BufReader<TcpStream>, timeout: Duration) -> io::Result<Option<String>> {
    let deadline = Instant::now() + timeout;
    let mut bytes = Vec::new();
    loop {
        let remaining = deadline
            .checked_duration_since(Instant::now())
            .ok_or_else(|| io::Error::new(io::ErrorKind::TimedOut, "line timeout"))?;
        reader.get_ref().set_read_timeout(Some(remaining))?;
        let chunk = reader.fill_buf()?;
        if chunk.is_empty() {
            return Ok(None);
        }
        let end = chunk.iter().position(|&b| b == b'\n');
        let count = end.map_or(chunk.len(), |n| n + 1);
        if bytes.len() + count > MAX_LINE {
            return Err(io::Error::new(io::ErrorKind::InvalidData, "line too long"));
        }
        bytes.extend_from_slice(&chunk[..count]);
        reader.consume(count);
        if end.is_some() {
            while matches!(bytes.last(), Some(b'\n' | b'\r')) {
                bytes.pop();
            }
            return String::from_utf8(bytes)
                .map(Some)
                .map_err(|_| io::Error::new(io::ErrorKind::InvalidData, "invalid UTF-8"));
        }
    }
}

fn send(stream: &mut TcpStream, message: &str) -> io::Result<()> {
    stream.write_all(message.as_bytes())
}

fn handle(mut stream: TcpStream, servers: &Mutex<Vec<Server>>) -> io::Result<()> {
    stream.set_write_timeout(Some(Duration::from_secs(5)))?;
    let ipv4 = match stream.peer_addr()?.ip() {
        IpAddr::V4(_) => true,
        IpAddr::V6(ip) => ip.to_ipv4_mapped().is_some(),
    };
    send(&mut stream, "Authentication required:\n")?;
    let mut reader = BufReader::new(stream.try_clone()?);
    let auth = match line(&mut reader, Duration::from_secs(5))? {
        Some(auth) => auth,
        None => return Ok(()),
    };
    let (username, password) = auth.split_once(':').unwrap_or(("", ""));
    let authenticated = {
        let mut state = servers.lock().unwrap();
        let found = state.iter().position(|s| {
            !s.config.disabled
                && !username.is_empty()
                && !password.is_empty()
                && s.config.username == username
                && s.config.password == password
        });
        match found {
            None => Err("Wrong username and/or password.\n"),
            Some(i) if state[i].connected => Err("Only one connection per user allowed.\n"),
            Some(i) => {
                state[i].connected = true;
                state[i].ipv4 = ipv4;
                state[i].stats.clear();
                Ok(i)
            }
        }
    };
    let index = match authenticated {
        Ok(index) => index,
        Err(message) => {
            send(&mut stream, message)?;
            return Ok(());
        }
    };
    let result = session(&mut stream, &mut reader, servers, index, ipv4);
    let mut state = servers.lock().unwrap();
    state[index].connected = false;
    state[index].stats.clear();
    result
}

fn session(
    stream: &mut TcpStream,
    reader: &mut BufReader<TcpStream>,
    servers: &Mutex<Vec<Server>>,
    index: usize,
    ipv4: bool,
) -> io::Result<()> {
    send(
        stream,
        if ipv4 {
            "Authentication successful. Access granted.\nYou are connecting via: IPv4\n"
        } else {
            "Authentication successful. Access granted.\nYou are connecting via: IPv6\n"
        },
    )?;
    let mut pong = false;
    while let Some(message) = line(reader, Duration::from_secs(15))? {
        if message == "logout" {
            break;
        }
        if let Some(value) = message.strip_prefix("pong") {
            match value.trim() {
                "1" | "on" => pong = true,
                "0" | "off" => pong = false,
                _ => {}
            }
        } else if let Some(data) = message.strip_prefix("update") {
            let parsed = serde_json::from_str::<Value>(data.trim());
            let ok = if let Ok(Value::Object(update)) = parsed {
                let mut state = servers.lock().unwrap();
                let stats = &mut state[index].stats;
                for key in [
                    "uptime",
                    "load",
                    "network_rx",
                    "network_tx",
                    "network_in",
                    "network_out",
                    "memory_total",
                    "memory_used",
                    "swap_total",
                    "swap_used",
                    "hdd_total",
                    "hdd_used",
                    "cpu",
                ] {
                    if let Some(value) = update.get(key).filter(|v| v.is_number()) {
                        stats.insert(key.to_owned(), value.clone());
                    }
                }
                let other = if ipv4 { "online6" } else { "online4" };
                if let Some(value) = update.get(other).filter(|v| v.is_boolean()) {
                    stats.insert(other.to_owned(), value.clone());
                }
                if let Some(value) = update.get("custom").filter(|v| v.is_string()) {
                    stats.insert("custom".to_owned(), value.clone());
                }
                true
            } else {
                false
            };
            if pong {
                send(stream, if ok { "0\n" } else { "1\n" })?;
            }
        } else if pong {
            send(stream, "1\n")?;
        }
    }
    Ok(())
}

fn snapshot(servers: &[Server]) -> Value {
    let entries: Vec<Value> = servers
        .iter()
        .filter(|s| !s.config.disabled)
        .map(|s| {
            let mut entry = Map::new();
            entry.insert("name".into(), json!(s.config.name));
            entry.insert("type".into(), json!(s.config.kind));
            entry.insert("host".into(), json!(s.config.host));
            entry.insert("location".into(), json!(s.config.location));
            entry.insert("region".into(), json!(s.config.region));
            let online4 = s.connected
                && (s.ipv4
                    || s.stats
                        .get("online4")
                        .and_then(Value::as_bool)
                        .unwrap_or(false));
            let online6 = s.connected
                && (!s.ipv4
                    || s.stats
                        .get("online6")
                        .and_then(Value::as_bool)
                        .unwrap_or(false));
            entry.insert("online4".into(), json!(online4));
            entry.insert("online6".into(), json!(online6));
            if s.connected {
                for key in [
                    "load",
                    "network_rx",
                    "network_tx",
                    "network_in",
                    "network_out",
                    "memory_total",
                    "memory_used",
                    "swap_total",
                    "swap_used",
                    "hdd_total",
                    "hdd_used",
                    "cpu",
                ] {
                    entry.insert(key.into(), s.stats.get(key).cloned().unwrap_or(json!(0)));
                }
                entry.insert(
                    "custom".into(),
                    s.stats.get("custom").cloned().unwrap_or(json!("")),
                );
                let uptime = s.stats.get("uptime").and_then(Value::as_u64).unwrap_or(0);
                let formatted = if uptime >= 86400 {
                    format!("{} 天", uptime / 86400)
                } else {
                    format!(
                        "{:02}:{:02}:{:02}",
                        uptime / 3600,
                        uptime / 60 % 60,
                        uptime % 60
                    )
                };
                entry.insert("uptime".into(), json!(formatted));
            }
            Value::Object(entry)
        })
        .collect();
    let updated = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
        .to_string();
    json!({"servers": entries, "updated": updated})
}

fn write_snapshot(path: &Path, servers: &Mutex<Vec<Server>>) -> io::Result<()> {
    let data = { snapshot(&servers.lock().unwrap()) };
    let temp = path.with_file_name("stats.json~");
    let mut file = BufWriter::new(File::create(&temp)?);
    serde_json::to_writer(&mut file, &data)?;
    file.flush()?;
    fs::rename(temp, path)
}

fn run() -> Result<(), Box<dyn std::error::Error>> {
    let mut config = PathBuf::from("config.json");
    let mut web = PathBuf::from("../web");
    let mut bind = String::new();
    let mut port = 35601u16;
    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        let (key, value) = match arg.split_once('=') {
            Some((key, value)) => (key.to_owned(), value.to_owned()),
            None if arg == "--help" || arg == "-h" => {
                println!("Usage: status-server [--config=FILE] [--web-dir=DIR] [--bind=ADDRESS] [--port=PORT]");
                return Ok(());
            }
            None => (arg, args.next().ok_or("missing option value")?),
        };
        match key.as_str() {
            "--config" | "-c" => config = value.into(),
            "--web-dir" | "-d" => web = value.into(),
            "--bind" | "-b" => bind = value,
            "--port" | "-p" => port = value.parse()?,
            _ => return Err(format!("unknown option: {key}").into()),
        }
    }
    let parsed: Config = serde_json::from_reader(File::open(config)?)?;
    let servers = Arc::new(Mutex::new(
        parsed
            .servers
            .into_iter()
            .map(|config| Server {
                config,
                connected: false,
                ipv4: false,
                stats: Map::new(),
            })
            .collect::<Vec<_>>(),
    ));
    if !web.is_dir() {
        return Err("web directory does not exist".into());
    }
    let dir = web.join("json");
    fs::create_dir_all(&dir)?;
    let path = dir.join("stats.json");
    let listener = if bind.is_empty() {
        TcpListener::bind(("::", port)).or_else(|_| TcpListener::bind(("0.0.0.0", port)))?
    } else {
        let address = bind.trim_start_matches('[').trim_end_matches(']');
        TcpListener::bind((address, port))?
    };
    write_snapshot(&path, &servers)?;
    let writer_state = Arc::clone(&servers);
    thread::spawn(move || loop {
        thread::sleep(Duration::from_secs(1));
        if let Err(error) = write_snapshot(&path, &writer_state) {
            eprintln!("Cannot write stats: {error}");
        }
    });
    let connections = Arc::new(AtomicUsize::new(0));
    for incoming in listener.incoming() {
        match incoming {
            Ok(stream) => {
                if connections.fetch_add(1, Ordering::Relaxed) >= MAX_CONNECTIONS {
                    connections.fetch_sub(1, Ordering::Relaxed);
                    continue;
                }
                let state = Arc::clone(&servers);
                let count = Arc::clone(&connections);
                thread::spawn(move || {
                    let _ = handle(stream, &state);
                    count.fetch_sub(1, Ordering::Relaxed);
                });
            }
            Err(error) => eprintln!("Accept failed: {error}"),
        }
    }
    Ok(())
}

fn main() {
    if let Err(error) = run() {
        eprintln!("status-server: {error}");
        std::process::exit(1);
    }
}
