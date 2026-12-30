use serde::Deserialize;
use serde_json::{json, Map, Value};
use std::collections::VecDeque;
use std::env;
use std::fs;
use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::process::{self, Command};
use std::thread;
use std::time::Duration;

#[derive(Deserialize)]
struct Config {
    server: String,
    port: u16,
    username: String,
    password: String,
    #[serde(default)]
    vnstat: bool,
}

fn invalid_data(message: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, message)
}

fn number(s: Option<&str>) -> io::Result<u64> {
    s.and_then(|v| v.parse().ok())
        .ok_or_else(|| invalid_data("invalid metric"))
}

fn cpu_time() -> io::Result<(u64, u64)> {
    let stat = fs::read_to_string("/proc/stat")?;
    let mut fields = stat
        .lines()
        .next()
        .ok_or_else(|| invalid_data("missing CPU statistics"))?
        .split_whitespace();
    if fields.next() != Some("cpu") {
        return Err(invalid_data("missing aggregate CPU"));
    }
    let times: Vec<u64> = fields
        .map(|v| {
            v.parse()
                .map_err(|_| invalid_data("invalid CPU statistics"))
        })
        .collect::<io::Result<_>>()?;
    if times.len() < 4 {
        return Err(invalid_data("incomplete CPU statistics"));
    }
    Ok((times.iter().sum(), times[3]))
}

fn memory() -> io::Result<(u64, u64, u64, u64)> {
    let text = fs::read_to_string("/proc/meminfo")?;
    let mut values = [None; 6];
    for line in text.lines() {
        let mut parts = line.split_whitespace();
        let index = match parts.next() {
            Some("MemTotal:") => 0,
            Some("MemFree:") => 1,
            Some("Buffers:") => 2,
            Some("Cached:") => 3,
            Some("SwapTotal:") => 4,
            Some("SwapFree:") => 5,
            _ => continue,
        };
        values[index] = Some(number(parts.next())?);
    }
    let [Some(total), Some(free), Some(buffers), Some(cached), Some(swap), Some(swap_free)] =
        values
    else {
        return Err(invalid_data("incomplete memory statistics"));
    };
    Ok((
        total,
        total.saturating_sub(free.saturating_add(buffers).saturating_add(cached)),
        swap,
        swap.saturating_sub(swap_free),
    ))
}

fn disk() -> io::Result<(u64, u64)> {
    let output = Command::new("df")
        .env("LC_ALL", "C")
        .args([
            "-Tlm", "--total", "-t", "ext4", "-t", "ext3", "-t", "ext2", "-t", "reiserfs", "-t",
            "jfs", "-t", "ntfs", "-t", "fat32", "-t", "btrfs", "-t", "fuseblk", "-t", "zfs", "-t",
            "simfs", "-t", "xfs", "-t", "overlay",
        ])
        .output()?;
    let text = String::from_utf8_lossy(&output.stdout);
    let line = text
        .lines()
        .find(|line| line.split_whitespace().next() == Some("total"))
        .ok_or_else(|| invalid_data("missing df total"))?;
    let mut parts = line.split_whitespace();
    parts.next();
    parts.next();
    Ok((number(parts.next())?, number(parts.next())?))
}

fn traffic() -> io::Result<(u64, u64)> {
    let text = fs::read_to_string("/proc/net/dev")?;
    let mut rx = 0u64;
    let mut tx = 0u64;
    for line in text.lines() {
        let Some((name, stats)) = line.split_once(':') else {
            continue;
        };
        let name = name.trim();
        if ["lo", "tun", "kube", "docker", "vmbr", "br-", "vnet", "veth"]
            .iter()
            .any(|part| name.contains(part))
        {
            continue;
        }
        let mut fields = stats.split_whitespace();
        rx = rx.saturating_add(number(fields.next())?);
        tx = tx.saturating_add(number(fields.nth(7))?);
    }
    Ok((rx, tx))
}

fn vnstat_traffic() -> io::Result<(u64, u64)> {
    let output = Command::new("vnstat").args(["--oneline", "b"]).output()?;
    if !output.status.success() {
        return Err(invalid_data("vnstat failed"));
    }
    let text = String::from_utf8_lossy(&output.stdout);
    if text.contains("Not enough data available yet") {
        return Ok((0, 0));
    }
    let mut fields = text.trim().split(';');
    let rx = number(fields.nth(8))?;
    let tx = number(fields.next())?;
    Ok((rx, tx))
}

fn reachable(ipv6: bool) -> bool {
    let host = if ipv6 {
        "ipv6.google.com"
    } else {
        "ipv4.google.com"
    };
    (host, 80)
        .to_socket_addrs()
        .map(|addresses| {
            addresses
                .filter(|a| a.is_ipv6() == ipv6)
                .any(|addr| TcpStream::connect_timeout(&addr, Duration::from_secs(2)).is_ok())
        })
        .unwrap_or(false)
}

fn read_message(reader: &mut BufReader<TcpStream>) -> io::Result<String> {
    let mut line = String::new();
    reader.take(1024).read_line(&mut line)?;
    if !line.ends_with('\n') {
        return Err(invalid_data("incomplete server response"));
    }
    Ok(line
        .trim_matches(|c: char| c == '\0' || c.is_whitespace())
        .to_owned())
}

fn connect(config: &Config) -> io::Result<(BufReader<TcpStream>, bool)> {
    let addresses = (config.server.as_str(), config.port).to_socket_addrs()?;
    let mut last_error = io::Error::new(io::ErrorKind::AddrNotAvailable, "server has no addresses");
    for addr in addresses {
        match TcpStream::connect_timeout(&addr, Duration::from_secs(30)) {
            Ok(mut stream) => {
                stream.set_read_timeout(Some(Duration::from_secs(30)))?;
                stream.set_write_timeout(Some(Duration::from_secs(30)))?;
                let mut reader = BufReader::new(stream.try_clone()?);
                if !read_message(&mut reader)?.contains("Authentication required") {
                    return Err(invalid_data("server did not request authentication"));
                }
                writeln!(stream, "{}:{}", config.username, config.password)?;
                let response = read_message(&mut reader)?;
                if !response.contains("Authentication successful") {
                    return Err(invalid_data("authentication failed"));
                }
                let family = if response.contains("You are connecting via") {
                    response
                } else {
                    read_message(&mut reader)?
                };
                let check_ipv6 = if family.contains("IPv4") {
                    true
                } else if family.contains("IPv6") {
                    false
                } else {
                    return Err(invalid_data("server did not identify IP family"));
                };
                return Ok((reader, check_ipv6));
            }
            Err(error) => last_error = error,
        }
    }
    Err(last_error)
}

fn run_session(config: &Config) -> io::Result<()> {
    let (mut reader, check_ipv6) = connect(config)?;
    let mut previous_cpu = cpu_time()?;
    let mut history = VecDeque::with_capacity(10);
    history.push_back(traffic()?);
    let mut check_timer = 0u32;
    loop {
        thread::sleep(Duration::from_secs(1));
        let current_cpu = cpu_time()?;
        let total = current_cpu.0.saturating_sub(previous_cpu.0);
        let idle = current_cpu.1.saturating_sub(previous_cpu.1);
        let cpu = if total == 0 {
            0.0
        } else {
            ((100.0 - idle as f64 / total as f64 * 100.0) * 10.0).round() / 10.0
        };
        previous_cpu = current_cpu;
        let current = traffic()?;
        if history.len() == 10 {
            history.pop_front();
        }
        history.push_back(current);
        let first = history.front().copied().unwrap_or(current);
        let rx = current.0.saturating_sub(first.0) / history.len() as u64;
        let tx = current.1.saturating_sub(first.1) / history.len() as u64;
        let (net_in, net_out) = if config.vnstat {
            vnstat_traffic()?
        } else {
            current
        };
        let uptime_text = fs::read_to_string("/proc/uptime")?;
        let uptime = number(
            uptime_text
                .split_whitespace()
                .next()
                .and_then(|v| v.split('.').next()),
        )?;
        let load_text = fs::read_to_string("/proc/loadavg")?;
        let load: f64 = load_text
            .split_whitespace()
            .next()
            .and_then(|v| v.parse::<f64>().ok())
            .ok_or_else(|| invalid_data("invalid load average"))?;
        let load = (load * 10.0).round() / 10.0;
        let (memory_total, memory_used, swap_total, swap_used) = memory()?;
        let (hdd_total, hdd_used) = disk()?;
        let mut update = Map::new();
        if check_timer == 0 {
            update.insert(
                if check_ipv6 { "online6" } else { "online4" }.to_owned(),
                json!(reachable(check_ipv6)),
            );
            check_timer = 150;
        } else {
            check_timer -= 1;
        }
        for (key, value) in [
            ("uptime", json!(uptime)),
            ("load", json!(load)),
            ("memory_total", json!(memory_total)),
            ("memory_used", json!(memory_used)),
            ("swap_total", json!(swap_total)),
            ("swap_used", json!(swap_used)),
            ("hdd_total", json!(hdd_total)),
            ("hdd_used", json!(hdd_used)),
            ("cpu", json!(cpu)),
            ("network_rx", json!(rx)),
            ("network_tx", json!(tx)),
            ("network_in", json!(net_in)),
            ("network_out", json!(net_out)),
        ] {
            update.insert(key.to_owned(), value);
        }
        let message = format!("update {}\n", Value::Object(update));
        reader.get_mut().write_all(message.as_bytes())?;
    }
}

fn main() {
    let mut args = env::args_os();
    let program = args.next().unwrap_or_default();
    let path = match (args.next(), args.next()) {
        (Some(path), None) => path,
        _ => {
            eprintln!("Usage: {} <config.json>", program.to_string_lossy());
            process::exit(2);
        }
    };
    let config: Config = match fs::read(&path)
        .map_err(|e| e.to_string())
        .and_then(|bytes| serde_json::from_slice(&bytes).map_err(|e| e.to_string()))
    {
        Ok(config) => config,
        Err(error) => {
            eprintln!("Invalid client config: {error}");
            process::exit(1);
        }
    };
    if config.username.is_empty()
        || config.password.is_empty()
        || config
            .username
            .contains(|c| c == ':' || c == '\r' || c == '\n')
        || config.password.contains(|c| c == '\r' || c == '\n')
    {
        eprintln!("Invalid client credentials");
        process::exit(1);
    }
    loop {
        if let Err(error) = run_session(&config) {
            eprintln!("Disconnected: {error}");
        }
        thread::sleep(Duration::from_secs(3));
    }
}
