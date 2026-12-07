#!/usr/bin/env python3
"""Local stand-in for the ITOM Cloud Services gateway (demo workaround, not a ServiceNow product).

/etc/hosts (or the Windows hosts file) points the gateway hostname at
127.0.0.1, so the Agent Client Collector connects here.
  * HTTP/1.1 POST .../ingest  -> forwarded to the instance's "AICT Ingest Bridge" REST endpoint,
    which hands the message to sn_acc_shadow_ai.AIGDiscoveryDispatcher (the same handler the
    missing Hermes stream would call).
  * Anything else (the agent's gRPC control channel, other HTTP calls) -> relayed unchanged to
    the real gateway over a new TLS connection that presents the agent's own client certificate.

Runs on macOS (LaunchDaemon, binds as root then drops to "run_as") and Windows (scheduled task as
SYSTEM; no "run_as", and "log_file" because a task has no stdout). Optional config keys:
  run_as     POSIX user to switch to after binding (macOS: _servicenow). Ignored on Windows.
  log_file   append the server log here instead of stdout (Windows).

Modes:
  bridge.py CONFIG                         run the server (used by the LaunchDaemon / scheduled task)
  bridge.py CONFIG --selftest              POST an empty batch to the instance endpoint and exit
  bridge.py CONFIG --fetch-config DIR      download the AI proxy config files from the instance
          [--domains "a.com b.com"] [--no-parser]
"""
import argparse
import asyncio
import base64
import gzip
import json
import os
import re
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib

try:
    import pwd  # POSIX only; the Windows bridge runs as SYSTEM and never switches user
except ImportError:
    pwd = None

WINDOWS = sys.platform == "win32"
MAX_BODY = 16 * 1024 * 1024

ap = argparse.ArgumentParser()
ap.add_argument("config")
ap.add_argument("--selftest", action="store_true")
ap.add_argument("--fetch-config", metavar="DIR")
ap.add_argument("--domains", default="")
ap.add_argument("--no-parser", action="store_true")
args = ap.parse_args()


def log(msg):
    print(time.strftime("%Y-%m-%dT%H:%M:%S"), msg, flush=True)


with open(args.config, encoding="utf-8-sig") as f:  # -sig: tolerate a BOM written by Windows tools
    cfg = json.load(f)
with open(cfg["cred_file"], encoding="utf-8-sig") as f:
    _cred = json.load(f)
AUTH = "Basic " + base64.b64encode(
    ("%s:%s" % (_cred["user"], _cred["password"])).encode()).decode()
del _cred
INSTANCE = cfg["instance_url"].rstrip("/")
INGEST_URL = INSTANCE + cfg["bridge_path"]


def http(url, data=None, method="GET", timeout=60):
    """Blocking call to the instance. Returns (status, body bytes)."""
    req = urllib.request.Request(url, data=data, method=method, headers={
        "Authorization": AUTH,
        "Content-Type": "application/json",
        "Accept": "application/json, */*",
        "User-Agent": "sn-ingest-bridge/1.1",
    })
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()
    except Exception as e:  # network / TLS failure
        return 502, json.dumps({"status": "FAILED", "message": "bridge: %s" % e}).encode()


def post_to_instance(body):
    return http(INGEST_URL, data=body, method="POST")


# --------------------------------------------------------------------------- selftest
if args.selftest:
    status, resp = post_to_instance(b"[]")
    print("instance endpoint answered HTTP %d: %s" % (status, resp[:300].decode("utf-8", "replace")))
    sys.exit(0 if status == 200 else 1)


# --------------------------------------------------------------------------- fetch-config
def api_json(path):
    status, body = http(INSTANCE + path)
    if status != 200:
        raise SystemExit("instance answered HTTP %d for %s: %s" % (
            status, path.split("?")[0], body[:200].decode("utf-8", "replace")))
    return json.loads(body)


def download_config_file(name):
    q = urllib.parse.quote("name=%s^active=true^ORDERBYDESCsys_updated_on" % name)
    rows = api_json("/api/now/table/sn_agent_configuration_file?sysparm_query=%s"
                    "&sysparm_fields=sys_id,name&sysparm_limit=1" % q)["result"]
    if not rows:
        return None
    aq = urllib.parse.quote("table_name=sn_agent_configuration_file^table_sys_id=%s^file_name=%s"
                            "^ORDERBYDESCsys_created_on" % (rows[0]["sys_id"], name))
    atts = api_json("/api/now/attachment?sysparm_query=%s&sysparm_limit=1" % aq)["result"]
    if not atts:
        return None
    status, body = http(INSTANCE + "/api/now/attachment/%s/file" % atts[0]["sys_id"])
    if status != 200:
        raise SystemExit("could not download %s (HTTP %d)" % (name, status))
    return body


if args.fetch_config:
    out = args.fetch_config
    os.makedirs(out, exist_ok=True)
    wanted = args.domains.split()
    if not args.no_parser:
        parser = download_config_file("ai_parser.json")
        if parser is None:
            raise SystemExit("ai_parser.json not found on the instance (is the ACC for AICT app installed?)")
        json.loads(parser)
        open(os.path.join(out, "ai_parser.json"), "wb").write(parser)
        print("ai_parser.json: %d bytes (from the instance)" % len(parser))
    raw = download_config_file("ai-monitored-domains.json")
    base = json.loads(raw) if raw else {"version": "1.0", "monitored_domains": [], "ignored_domains": []}
    by_pattern = {d.get("domain_pattern"): d for d in base.get("monitored_domains", [])}
    chosen = []
    for dom in wanted:
        entry = by_pattern.get(dom) or {"domain_pattern": dom, "match_type": "exact", "source": "ServiceNow"}
        chosen.append(entry)
    base["monitored_domains"] = chosen
    base["generated_at"] = time.strftime("%Y-%m-%d %H:%M:%S")
    json.dump(base, open(os.path.join(out, "ai-monitored-domains.json"), "w"), indent=2)
    print("ai-monitored-domains.json: %d domains (%s)" % (len(chosen), ", ".join(wanted)))
    sys.exit(0)


# --------------------------------------------------------------------------- server
import subprocess  # noqa: E402

if cfg.get("log_file"):
    # Windows scheduled tasks have no stdout: send the log (and any traceback) to a file.
    sys.stdout = sys.stderr = open(cfg["log_file"], "a", buffering=1, encoding="utf-8")

GW_HOST = cfg["gateway_host"]
if not re.match(r"^[A-Za-z0-9.-]+$", GW_HOST):
    raise SystemExit("gateway_host is not a host name: %r" % GW_HOST)
_ips = cfg["gateway_ips"]
GW_IPS = [_ips] if isinstance(_ips, str) else list(_ips)  # install-time answer; refreshed below


def dns_lookup_cmd(host):
    """A DNS query that skips the hosts file, which points the gateway name at this bridge."""
    if WINDOWS:
        return ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command",
                "(Resolve-DnsName -Name '%s' -Type A -DnsOnly -NoHostsFile -QuickTimeout "
                "-ErrorAction Stop | Where-Object { $_.Type -eq 'A' }).IPAddress" % host]
    return ["/usr/bin/dig", "+short", "+time=3", "+tries=2", "A", host]  # dig ignores /etc/hosts


def resolve_gateway():
    """Look the gateway up in DNS, bypassing the hosts file."""
    global GW_IPS
    try:
        out = subprocess.run(dns_lookup_cmd(GW_HOST),
                             capture_output=True, text=True, timeout=15).stdout.split()
        ips = [x for x in out if x.count(".") == 3 and x.replace(".", "").isdigit()]
        if ips and ips != GW_IPS:
            log("gateway %s now resolves to %s" % (GW_HOST, ips))
            GW_IPS = ips
    except Exception as e:
        log("gateway lookup failed (%s); keeping %s" % (e, GW_IPS))

# TLS contexts are built before privileges are dropped (key files are not world-readable).
server_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
server_ctx.load_cert_chain(cfg["server_cert"], cfg["server_key"])
server_ctx.set_alpn_protocols(["h2", "http/1.1"])


def upstream_ctx(alpn):
    ctx = ssl.create_default_context()
    ctx.load_cert_chain(cfg["client_cert"], cfg["client_key"])
    ctx.set_alpn_protocols([alpn])
    return ctx


UP_H2 = upstream_ctx("h2")
UP_H1 = upstream_ctx("http/1.1")


def describe(body):
    """Short, prompt-free summary of an ingest body for the log."""
    try:
        msgs = json.loads(body)
    except Exception:
        return "non-JSON body"
    msgs = msgs if isinstance(msgs, list) else [msgs]
    kinds = []
    for m in msgs:
        kind = m.get("type") if isinstance(m, dict) else "?"
        try:
            inner = json.loads(m.get("payload"))
            if isinstance(inner, dict) and inner.get("message_type"):
                kind = "%s/%s" % (kind, inner["message_type"])
        except Exception:
            pass
        kinds.append(str(kind))
    return "%d msg(s): %s" % (len(msgs), ",".join(kinds))


async def pump(src, dst):
    """Copy one direction until EOF or error. Does not close anything itself."""
    try:
        while True:
            data = await src.read(65536)
            if not data:
                break
            dst.write(data)
            await dst.drain()
    except Exception:
        pass


def close_quietly(*writers):
    for w in writers:
        try:
            w.close()
        except Exception:
            pass


async def connect_gateway(ctx):
    last = None
    for attempt in (1, 2):
        for ip in GW_IPS:
            try:
                return await asyncio.wait_for(
                    asyncio.open_connection(ip, 443, ssl=ctx, server_hostname=GW_HOST), 15)
            except Exception as e:
                last = e
        if attempt == 1:  # every address failed: the gateway may have moved
            await asyncio.get_running_loop().run_in_executor(None, resolve_gateway)
    raise ConnectionError(last)


async def relay(reader, writer, initial, ctx, label):
    """Relay a decrypted client stream to the real gateway over a new mTLS connection."""
    try:
        ur, uw = await connect_gateway(ctx)
    except Exception as e:
        log("%s: cannot reach real gateway %s %s (%s)" % (label, GW_HOST, GW_IPS, e))
        close_quietly(writer)
        return
    try:
        if initial:
            uw.write(initial)
            await uw.drain()
        up = asyncio.ensure_future(pump(reader, uw))
        down = asyncio.ensure_future(pump(ur, writer))
        done, pending = await asyncio.wait({up, down}, return_when=asyncio.FIRST_COMPLETED)
        if pending:
            # One side finished; give the other a moment to flush what is in flight.
            await asyncio.wait(pending, timeout=5)
            for t in pending:
                t.cancel()
    except Exception as e:
        log("%s: relay error (%s)" % (label, e))
    finally:
        close_quietly(uw, writer)
    log("%s: relay closed" % label)


async def read_body(reader, headers):
    if headers.get("transfer-encoding", "").lower() == "chunked":
        body = b""
        while True:
            size = int((await reader.readuntil(b"\r\n")).split(b";")[0].strip(), 16)
            if size == 0:
                await reader.readuntil(b"\r\n")  # end of (empty) trailer
                return body
            body += await reader.readexactly(size)
            await reader.readexactly(2)
            if len(body) > MAX_BODY:
                raise ValueError("body too large")
    length = int(headers.get("content-length", "0"))
    if length > MAX_BODY:
        raise ValueError("body too large")
    return await reader.readexactly(length)


async def handle(reader, writer):
    peer = writer.get_extra_info("peername")
    sslobj = writer.get_extra_info("ssl_object")
    alpn = sslobj.selected_alpn_protocol() if sslobj else None
    label = "conn %s:%s alpn=%s" % (peer[0], peer[1], alpn)
    if alpn == "h2":
        log("%s -> relay to gateway (gRPC/h2)" % label)
        await relay(reader, writer, b"", UP_H2, label)
        return
    try:
        head = await reader.readuntil(b"\r\n\r\n")
    except Exception:
        writer.close()
        return
    lines = head.decode("latin-1").split("\r\n")
    try:
        method, path, _ = lines[0].split(" ", 2)
    except ValueError:
        writer.close()
        return
    headers = {}
    for ln in lines[1:]:
        if ":" in ln:
            k, v = ln.split(":", 1)
            headers[k.strip().lower()] = v.strip()

    if method == "POST" and path.split("?")[0].rstrip("/").endswith("/ingest"):
        try:
            body = await read_body(reader, headers)
            enc = headers.get("content-encoding", "").lower()
            if enc == "gzip":
                body = gzip.decompress(body)
            elif enc == "deflate":
                body = zlib.decompress(body)
            summary = describe(body)
            status, resp = await asyncio.get_running_loop().run_in_executor(
                None, post_to_instance, body)
        except Exception as e:
            summary, status = "unreadable request", 400
            resp = json.dumps({"status": "FAILED", "message": "bridge: %s" % e}).encode()
        log("%s POST %s %s -> instance HTTP %d %s" % (
            label, path, summary, status, resp[:200].decode("utf-8", "replace")))
        reason = "OK" if status == 200 else "Error"
        writer.write(("HTTP/1.1 %d %s\r\nContent-Type: application/json\r\n"
                      "Content-Length: %d\r\nConnection: close\r\n\r\n" % (
                          status, reason, len(resp))).encode() + resp)
        try:
            await writer.drain()
        finally:
            writer.close()
        return

    # Relay this one request with "Connection: close", so the client opens a new connection for
    # its next request. Otherwise a later POST /ingest on this kept-alive socket would be piped
    # to the real gateway instead of the instance.
    kept = [ln for ln in lines[1:] if ln and not ln.lower().startswith(("connection:", "keep-alive:"))]
    head = ("\r\n".join([lines[0]] + kept + ["Connection: close"]) + "\r\n\r\n").encode("latin-1")
    log("%s %s %s -> relay to gateway" % (label, method, path))
    await relay(reader, writer, head, UP_H1, label)


def drop_privileges(user):
    if not user or pwd is None or os.getuid() != 0:  # Windows, or not started as root
        return
    pw = pwd.getpwnam(user)
    os.setgroups([])
    os.setgid(pw.pw_gid)
    os.setuid(pw.pw_uid)


async def refresh_gateway_periodically():
    while True:
        await asyncio.sleep(600)
        await asyncio.get_running_loop().run_in_executor(None, resolve_gateway)


async def main():
    await asyncio.get_running_loop().run_in_executor(None, resolve_gateway)
    asyncio.ensure_future(refresh_gateway_periodically())
    server = await asyncio.start_server(
        handle, cfg["listen_host"], cfg["listen_port"], ssl=server_ctx)
    drop_privileges(cfg.get("run_as"))
    who = ("uid %d" % os.getuid()) if hasattr(os, "getuid") else "Windows task user"
    log("listening on %s:%d as %s; ingest -> %s; other traffic -> %s %s" % (
        cfg["listen_host"], cfg["listen_port"], who, INGEST_URL, GW_HOST, GW_IPS))
    async with server:
        await server.serve_forever()


asyncio.run(main())
