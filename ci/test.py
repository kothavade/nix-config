import json, time
U = "email-mcp.service"
def call(name, args):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": args}})
    eris.succeed(f"cat > /tmp/b.json <<'X'\n{body}\nX")
    out = eris.succeed("curl -s --max-time 60 -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' -H 'mcp-protocol-version: 2025-06-18' --data @/tmp/b.json http://127.0.0.1:8090/mcp")
    print(name, out)
    assert '"result"' in out, out
    return out

def show():
    print(eris.execute(f"systemctl status {U} email-mcp-gate.service --no-pager -l; journalctl -b --no-pager -u {U} -u email-mcp-gate.service | tail -40")[1])

start_all()
eris.wait_for_unit("multi-user.target")
eris.fail(f"systemctl is-active {U}")
print(eris.succeed("cat /etc/resolv.conf; curl -s -o /dev/null -w '%{http_code}' https://mail-mcp.kothavade.com/mcp; getent ahosts imap.mail.me.com; getent ahosts smtp.mail.me.com"))
eris.succeed("umask 077; printf 'MCP_EMAIL_ADDRESS=nobody@example.com\\nMCP_EMAIL_PASSWORD=abcd-abcd-abcd-abcd\\n' > /var/lib/email-mcp/icloud.env")
print(eris.execute(f"systemctl start {U}"))
time.sleep(5)
show()
eris.succeed(f"systemctl is-active {U}")
eris.wait_for_open_port(8090, "127.0.0.1")
eris.succeed("curl -sf http://127.0.0.1:8090/healthz")
print(eris.succeed("ls -lnR /var/lib/email-mcp; id email-mcp; ss -ltnp"))
eris.succeed("test $(stat -c %U /var/lib/email-mcp/data/audit.log) = email-mcp")

with subtest("writes its state, reaches Apple"):
    call("list_accounts", {})
    out = call("list_mailboxes", {"account": "icloud"})
    assert "certificate" not in out and "AUTH" in out.upper(), out
    print(eris.execute("journalctl --no-pager -u email-mcp | tail -5")[1])
    call("schedule_email", {"account": "icloud", "to": ["nobody@example.com"], "subject": "x", "body": "x", "send_at": "2030-01-01T00:00:00Z"})
    print(eris.succeed("ls -lnR /var/lib/email-mcp/state /var/lib/email-mcp/data; cat /var/lib/email-mcp/data/audit.log"))
    eris.succeed("test $(find /var/lib/email-mcp/state -name '*.json' | wc -l) -ge 1")
    eris.succeed("test $(wc -l < /var/lib/email-mcp/data/audit.log) -ge 1")

with subtest("sandbox"):
    print(eris.succeed(f"systemd-analyze security --no-pager {U} | tail -60"))
    pid = eris.succeed(f"systemctl show -P MainPID {U}").strip()
    print(eris.succeed(f"cat /proc/{pid}/status | grep -i 'uid\\|cap\\|seccomp\\|nonew'; ls -la /proc/{pid}/root/ /proc/{pid}/root/etc /proc/{pid}/root/nix/store /proc/{pid}/root/var /proc/{pid}/root/bin 2>&1 || true"))
    eris.succeed("""cat > /tmp/net.js <<'X'
const net = require('net');
const t = (h, p) => new Promise(r => { const s = net.connect({host: h, port: p, timeout: 8000}); s.on('connect', () => { r(h + ' ok'); s.destroy(); }); s.on('error', e => r(h + ' ' + e.code)); s.on('timeout', () => { r(h + ' timeout'); s.destroy(); }); });
(async () => { for (const [h, p] of [['imap.mail.me.com', 993], ['smtp.mail.me.com', 587], ['one.one.one.one', 443], ['140.82.112.3', 443], ['127.0.0.1', 8090]]) console.log(await t(h, p)); })();
X""")
    out = eris.succeed(f"bash -c 'echo $$ > /sys/fs/cgroup/system.slice/{U}/cgroup.procs; exec nsenter -t {pid} -m -r -w $(readlink -f $(type -p node)) -e \"$(cat /tmp/net.js)\"'")
    print(out)
    assert "imap.mail.me.com ok" in out and "smtp.mail.me.com ok" in out and "140.82.112.3 ok" not in out
    eris.fail("su -s /bin/sh nobody -c 'cat /var/lib/email-mcp/icloud.env'")
    eris.fail(f"su -s /bin/sh nobody -c 'cat /proc/{pid}/environ'")
    assert "abcd" not in eris.succeed(f"systemctl show {U}")

with subtest("restarts after a crash, and checks the gate"):
    inv = eris.succeed("systemctl show -P InvocationID email-mcp-gate.service")
    eris.succeed(f"kill -9 {pid}")
    time.sleep(3)
    eris.wait_until_succeeds("curl -sf http://127.0.0.1:8090/healthz", timeout=60)
    assert inv != eris.succeed("systemctl show -P InvocationID email-mcp-gate.service")

with subtest("timer leaves a running server alone"):
    pid = eris.succeed(f"systemctl show -P MainPID {U}").strip()
    time.sleep(20)
    assert pid == eris.succeed(f"systemctl show -P MainPID {U}").strip()

with subtest("gate"):
    eris.succeed("mkdir -p /run/systemd/system/email-mcp-gate.service.d; printf '[Service]\\nExecStart=\\nExecStart=/bin/sh -c \"exit 1\"\\n' > /run/systemd/system/email-mcp-gate.service.d/x.conf; systemctl daemon-reload")
    # A failing check doesn't stop a server that runs already, and lets none start.
    time.sleep(17)
    assert pid == eris.succeed(f"systemctl show -P MainPID {U}").strip()
    print(eris.succeed(f"time systemctl stop {U} 2>&1"))
    eris.succeed(f"systemctl show -P Result {U} | grep -x success")
    eris.fail(f"systemctl start {U}")
    time.sleep(35)
    show()
    eris.fail("curl -s http://127.0.0.1:8090/healthz")
    eris.succeed("rm -r /run/systemd/system/email-mcp-gate.service.d; systemctl daemon-reload")
    eris.wait_until_succeeds("curl -sf http://127.0.0.1:8090/healthz", timeout=40)

with subtest("setup"):
    rc, out = eris.execute("printf 'nobody@example.com\\nabcd-abcd-abcd-abcd\\n' | email-mcp-setup 2>&1")
    print(rc, out)
    print(eris.succeed("systemctl --failed --no-pager"))
