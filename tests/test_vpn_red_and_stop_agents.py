"""VPN_RED_CLIENTS is honoured (and reaches provisioning), and scenario-stop.sh deletes Caldera agents quietly (live defects of 2026-12-08)."""
import http.server, json, pathlib, re, subprocess, threading
ROOT = pathlib.Path(__file__).resolve().parent.parent


def count(kali, req=""):
    r = subprocess.run(["bash", "-c", '. scripts/lib-vpn.sh; red_vpn_count "$0" "$1"', str(kali), str(req)], cwd=ROOT, capture_output=True, text=True)
    return r.stdout.strip(), r.stderr


def test_requested_red_vpn_count_is_honoured_up_to_the_pool():
    assert count(1)[0] == "3" and count(3)[0] == "3" and count(6)[0] == "6"        # default: one per Kali box, never fewer than 3
    assert count(1, 1)[0] == "1" and count(3, 3)[0] == "3" and count(3, 4)[0] == "4" and count(1, 25)[0] == "25"
    assert count(6, 2)[0] == "2"                                                    # an explicit request wins over the Kali default
    assert count(1, 60) == ("60", "")
    n, err = count(1, 61)
    assert n == "60" and "over the Red pool" in err                                 # capped, and says so


def test_the_selection_value_reaches_provisioning():
    up = (ROOT / "scripts/range-up.sh").read_text()
    assert re.search(r"^export VPN_RED_CLIENTS\b", up, re.M)                        # it was sourced but never exported: 4 became 3
    pr = (ROOT / "scripts/provision-range.sh").read_text()
    assert 'red_vpn_count "${KALI_N:-1}" "${VPN_RED_CLIENTS:-}"' in pr


def _agent_script(env_path):
    s = (ROOT / "scripts/scenario-stop.sh").read_text()
    py = s[s.index("import json, urllib.error"):s.index("\nPY\n", s.index("import json, urllib.error"))]
    return py.replace("/etc/caldera-attack.env", str(env_path))


def test_agent_delete_is_quiet_on_success_and_when_already_gone_but_loud_on_real_failures(tmp_path):
    codes = {"ok": 204, "gone": 404, "bad": 500}
    class H(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def do_GET(self):
            body = json.dumps([{"paw": p, "host": "ip-10-0-10-%d" % i} for i, p in enumerate(codes, 10)]).encode()
            self.send_response(200); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
        def do_DELETE(self):
            self.send_response(codes[self.path.rsplit("/", 1)[1]]); self.send_header("Content-Length", "0"); self.end_headers()
    srv = http.server.HTTPServer(("127.0.0.1", 0), H); threading.Thread(target=srv.serve_forever, daemon=True).start()
    env = tmp_path / "env"; env.write_text("CALDERA_URL=http://127.0.0.1:%d\nCALDERA_API_KEY=k\n" % srv.server_port)
    out = subprocess.run(["python3", "-c", _agent_script(env)], capture_output=True, text=True, timeout=30).stdout
    srv.shutdown()
    assert "agent ok" not in out and "agent gone" not in out                         # success (empty body) and already-gone stay quiet
    assert "agent bad: delete failed (HTTP 500)" in out                              # a real failure is still reported
    assert out.strip().splitlines()[-1].startswith("[")                              # the host list still comes out
