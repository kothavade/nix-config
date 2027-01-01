start_all()
eris.wait_for_unit("multi-user.target")
B = "/var/lib/email-mcp"
eris.succeed(f"install -d -m 700 {B}; install -d -m 700 -o 1000 -g 1000 {B}/state {B}/data; install -d -o 1000 -g 1000 {B}/state/scheduled {B}/state/scheduled/sent; for f in {B}/data/audit.log {B}/state/scheduled/sent/a.json; do echo '{{}}' > $f; chown 1000:1000 $f; done; umask 077; printf 'MCP_EMAIL_ADDRESS=nobody@example.com\\nMCP_EMAIL_PASSWORD=x\\n' > {B}/icloud.env")
print(eris.succeed("/run/current-system/specialisation/native/bin/switch-to-configuration test 2>&1"))
eris.wait_until_succeeds("curl -sf http://127.0.0.1:8090/healthz")
print(eris.succeed(f"stat -c '%U %G %a %n' {B} {B}/* {B}/*/* {B}/*/*/*"))
print(eris.succeed("systemctl show -P ActiveState email-mcp; systemctl --failed --no-pager"))
print("OWNED_BY_OTHERS", eris.succeed(f"find {B}/state {B}/data ! -user email-mcp | wc -l"))
