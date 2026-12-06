#!/usr/bin/env python3
"""Spectator overview: turns a sanitised page into a still picture (PNG) on the scoring box, so spectators get
an image and nothing else: no markup, no links, no forms, no way through to the service.

The collector fetches the page once (as before), strips it and inlines its CSS and images; this module renders
that local copy with a headless renderer whose network is pointed at a closed port, and the copy carries a
Content-Security-Policy that allows no scripts and no loads beyond what is inlined.
So the renderer itself never contacts a range box. See docs/spectator-plan.md, stage 3.

Renderers, first found wins (SNAP_RENDERER names one by path):
    wkhtmltoimage            apt install wkhtmltopdf (scoring/deploy.sh does this)
    chromium / google-chrome a non-snap build (a snap cannot read files outside /home)
"""
import os, shutil, subprocess, tempfile

WIDTH, HEIGHT = 1280, 800
DEAD_PROXY = "127.0.0.1:9"          # the discard port: anything the renderer tries to load goes nowhere
# and the page copy itself forbids scripts and every load that is not already inlined
LOCKED = ('<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; style-src \'unsafe-inline\'; '
          'img-src data:; font-src data:; script-src \'none\'; form-action \'none\'">')


def renderer():
    want = os.environ.get("SNAP_RENDERER", "")
    if want:
        return want if os.path.isfile(want) and os.access(want, os.X_OK) else None
    for name in ("wkhtmltoimage", "chromium", "google-chrome", "chromium-browser"):
        p = shutil.which(name)
        if p and not p.startswith("/snap/"):
            return p
    return None


def command(exe, src, out):
    if "wkhtmltoimage" in os.path.basename(exe):
        return [exe, "--quiet", "--disable-javascript", "--disable-local-file-access", "--allow", os.path.dirname(src),
                "--proxy", "http://" + DEAD_PROXY, "--width", str(WIDTH), "--height", str(HEIGHT), "--format", "png", src, out]
    return [exe, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--mute-audio", "--no-first-run",
            "--proxy-server=" + DEAD_PROXY, "--proxy-bypass-list=<-loopback>",
            "--disable-background-networking", "--user-data-dir=" + os.path.join(os.path.dirname(out), ".chrome"),
            "--window-size=%d,%d" % (WIDTH, HEIGHT), "--screenshot=" + out, "file://" + src]


def render(html, out, timeout=40):
    """Write a PNG of html to out. -> None when it worked, else a short reason a spectator can read."""
    exe = renderer()
    if not exe:
        return "no picture renderer on the scoring box"
    work = tempfile.mkdtemp(prefix="snap-", dir=os.path.dirname(out) or None)
    try:
        src = os.path.join(work, "page.html")
        open(src, "w").write(LOCKED + html)
        png = os.path.join(work, "page.png")
        cmd = command(exe, src, png)
        if os.geteuid() == 0 and "wkhtmltoimage" not in exe:
            cmd.insert(1, "--no-sandbox")     # Chrome refuses root otherwise; its network is still closed
        env = dict(os.environ, QT_QPA_PLATFORM="offscreen")
        if "wkhtmltoimage" in exe and not os.environ.get("DISPLAY") and shutil.which("xvfb-run"):
            cmd = ["xvfb-run", "-a"] + cmd     # Ubuntu's build wants an X display; this gives it a private one
        try:
            subprocess.run(["nice", "-n", "10"] + cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=timeout, cwd=work, env=env)
        except (OSError, subprocess.TimeoutExpired):
            return "the picture took too long to make"
        if not os.path.isfile(png) or os.path.getsize(png) < 100:
            return "the picture could not be made"
        os.replace(png, out)
        return None
    finally:
        shutil.rmtree(work, ignore_errors=True)
