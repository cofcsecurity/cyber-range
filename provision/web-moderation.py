#!/usr/bin/env python3
"""Returns desk moderation: sign in to the site admin, read the review queue,
open new job applications, sign out. Runs from a systemd timer as its own user."""
import json
import os
import time

from playwright.sync_api import Error, sync_playwright

SITE = os.environ.get("MOD_SITE", "http://127.0.0.1")
USER, PASSWORD = os.environ["MOD_USER"], os.environ["MOD_PASSWORD"]
SEEN = os.path.join(os.environ.get("STATE_DIRECTORY", "/var/lib/acmee-moderation"), "seen.json")


def main():
    seen = set(json.load(open(SEEN))) if os.path.exists(SEEN) else set()
    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_page()
        page.set_default_timeout(15000)
        page.goto(SITE + "/admin")
        page.fill("#a-u", USER)
        page.fill("#a-p", PASSWORD)
        with page.expect_navigation():
            page.click("form.box button")
        page.wait_for_load_state("networkidle")
        time.sleep(8)   # reading the queue
        for href in page.eval_on_selector_all("a.resume", "els => els.map(e => e.getAttribute('href'))")[:5]:
            if href in seen:
                continue
            seen.add(href)
            try:
                page.goto(SITE + href)
                time.sleep(5)
            except Error:
                pass    # downloads instead of opening; fine
        page.goto(SITE + "/admin")
        time.sleep(3)
        browser.close()
    with open(SEEN, "w") as f:
        json.dump(sorted(seen)[-200:], f)


if __name__ == "__main__":
    main()
