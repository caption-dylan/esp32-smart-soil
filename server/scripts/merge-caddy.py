#!/usr/bin/env python3
"""Conservative migration of a simple existing IP Caddy site to /soil routing."""
import re
import sys
from pathlib import Path

BEGIN = "# BEGIN SMART-HOME MANAGED PATH"
END = "# END SMART-HOME MANAGED PATH"
OLD_BEGIN = "# BEGIN SMART-HOME MANAGED IP"
OLD_END = "# END SMART-HOME MANAGED IP"

def merge(source, ip, port):
    # Remove only the previous installer-owned standalone site, if present.
    if source.count(OLD_BEGIN) != source.count(OLD_END) or source.count(OLD_BEGIN) > 1:
        raise ValueError("Invalid old managed site markers")
    if OLD_BEGIN in source:
        old = re.compile(r"(?m)^" + re.escape(OLD_BEGIN) + r"\n.*?^" + re.escape(OLD_END) + r"\n?", re.S | re.M)
        source, count = old.subn("", source)
        if count != 1:
            raise ValueError("Cannot migrate old managed site")
    # The existing top-level site must be explicit and uniquely identifiable.
    opener = re.compile(r"(?m)^https://" + re.escape(ip) + r"(?::443)?[ \t]*\{[ \t]*\n")
    matches = list(opener.finditer(source))
    if len(matches) != 1:
        raise ValueError("Expected exactly one explicit https://IP site on port 443; configure /soil manually for custom layouts")
    start = matches[0].end()
    close = re.search(r"(?m)^}[ \t]*(?:\n|$)", source[start:])
    if not close:
        raise ValueError("Expected unindented closing brace for IP site")
    stop = start + close.start()
    body = source[start:stop]
    # An unmarked /soil route is administrator-owned; don't silently overwrite it.
    marker_re = re.compile(r"(?m)^[ \t]*" + re.escape(BEGIN) + r"\n.*?^[ \t]*" + re.escape(END) + r"[ \t]*\n(?:[ \t]*\n)?", re.S | re.M)
    count_begin, count_end = body.count(BEGIN), body.count(END)
    if count_begin != count_end or count_begin > 1:
        raise ValueError("Invalid managed path markers")
    if count_begin:
        body, n = marker_re.subn("", body)
        if n != 1:
            raise ValueError("Invalid managed path markers")
    # Only migrate a simple site consisting of a TLS block and one fallback.
    # Complex sites must be merged by an administrator.
    tls = re.search(r"(?m)^([ \t]+)tls[ \t]*\{\n.*?^\1\}[ \t]*\n", body, re.S | re.M)
    if tls is None:
        raise ValueError("Expected an explicit TLS block in the existing IP site")
    routing = body[:tls.start()] + body[tls.end():]
    if re.search(r"(?m)^[ \t]*(?:handle_path|handle|route|import|redir|rewrite|uri|respond|file_server)\b", body):
        # The one fallback handle created by this installer is the only supported handle.
        fallback = re.search(r"(?m)^([ \t]+)handle[ \t]*\{\n[ \t]+reverse_proxy[ \t]+([A-Za-z0-9_.:-]+)[ \t]*\n\1\}[ \t]*\n", body)
        if not count_begin or fallback is None:
            raise ValueError("Custom routes in the existing site; configure /soil manually")
        remainder = routing.replace(fallback.group(0), "", 1)
        if any(line.strip() and not line.lstrip().startswith("#") for line in remainder.splitlines()):
            raise ValueError("Conflicting custom routes; original configuration preserved")
        if fallback.group(2) in (f"127.0.0.1:{port}", f"localhost:{port}"):
            raise ValueError("Smart Home backend port conflicts with existing proxy")
        # Existing generated fallback is retained byte-for-byte.
        insert_at = fallback.start()
        indent = fallback.group(1)
    else:
        proxies = list(re.finditer(r"(?m)^([ \t]+)reverse_proxy[ \t]+([A-Za-z0-9_.:-]+)[ \t]*\n", body))
        if len(proxies) != 1:
            raise ValueError("Expected exactly one simple reverse_proxy in existing IP site")
        proxy = proxies[0]
        remainder = routing.replace(proxy.group(0), "", 1)
        if any(line.strip() and not line.lstrip().startswith("#") for line in remainder.splitlines()):
            raise ValueError("Unexpected directives in existing site; merge manually")
        indent = proxy.group(1)
        upstream = proxy.group(2)
        if upstream in (f"127.0.0.1:{port}", f"localhost:{port}"):
            raise ValueError("Smart Home backend port conflicts with existing proxy")
        insert_at = proxy.start()
        body = body[:proxy.start()] + f"{indent}handle {{\n{indent}    reverse_proxy {upstream}\n{indent}}}\n" + body[proxy.end():]
    route = (
        f"{indent}{BEGIN}\n"
        f"{indent}redir /soil /soil/ 308\n"
        f"{indent}handle_path /soil/* {{\n"
        f"{indent}    reverse_proxy 127.0.0.1:{port}\n"
        f"{indent}}}\n"
        f"{indent}{END}\n\n"
    )
    return source[:start] + body[:insert_at] + route + body[insert_at:] + source[stop:]

def main():
    if len(sys.argv) != 4:
        sys.exit("Usage: merge-caddy.py CADDYFILE PUBLIC_IP BACKEND_PORT")
    try:
        print(merge(Path(sys.argv[1]).read_text(), sys.argv[2], int(sys.argv[3])), end="")
    except (ValueError, OSError) as exc:
        sys.exit(str(exc))

if __name__ == "__main__":
    main()
