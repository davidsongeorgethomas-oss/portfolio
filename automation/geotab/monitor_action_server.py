#!/usr/bin/env python3
"""
Monitor Action Server
Listens on localhost:8765 for action button clicks from "Needs Review" emails.
  /process?ticket=GTSD-XXXXX  → post SHI comment + add to staged queue
  /skip?ticket=GTSD-XXXXX     → mark as manual (automation won't alert again)
  /health                     → health check
"""
import http.server
import urllib.parse
import urllib.request
import urllib.error
import json
import subprocess
import os
import base64
from datetime import datetime, timezone

import re

STATE_FILE    = os.path.expanduser("~/scripts/.monitor-tickets-state.json")
LEARNED_FILE  = os.path.expanduser("~/scripts/learned_keywords.json")
JIRA_BASE     = "https://api.atlassian.com/ex/jira/dc21e3f3-9d9e-4770-9521-547cf492d2cc/rest/api/2"
JIRA_BROWSE   = "https://geotab.atlassian.net/browse"
GCLOUD        = os.path.expanduser("~/.cache/gia/tools/gcloud/552.0.0/google-cloud-sdk/bin/gcloud")
SA_KEY        = os.path.expanduser("~/eum-sa-key.json")
PORT          = 8765

# Davidson's account ID for peripheral ticket assignment
DAVIDSON_ACCOUNT_ID = "<ATLASSIAN_ACCOUNT_ID_1>"

SHI_LINK = "[SHI|https://docs.google.com/document/d/1Rofe8OMu1DExSF5GU0lCOBxzJ917P6tYXk5aisjfMuw/edit?tab=t.0#heading=h.z27x8yefc1ly]"

def make_peripheral_comment(reporter_account_id):
    """Peripheral SHI order comment — resolve immediately after posting."""
    greeting = f"Hi [~accountId:{reporter_account_id}]," if reporter_account_id else "Hi there,"
    return (
        f"{greeting}\n\n"
        f"Please place an order for the peripheral device from {SHI_LINK} using this ticket number.\n\n"
        "Note: SHI's website may show items as backordered; however, please proceed with "
        "placing the order, as the stock information may not always be accurate.\n\n"
        "Once the order is placed, kindly share the order ID here for reference.\n\n"
        "This is an automated comment.\n\n"
        "Warm regards,\nEnd User Management"
    )

def make_monitor_comment(reporter_account_id):
    """Monitor SHI order comment — includes service tag instructions, wait before resolving."""
    greeting = f"Hi [~accountId:{reporter_account_id}]," if reporter_account_id else "Hi there,"
    return (
        f"{greeting}\n\n"
        f"Please place an order for a monitor from {SHI_LINK} using this ticket number.\n\n"
        "Note: SHI's website may display items as backordered; however, please proceed with "
        "placing the order as the stock information may not be accurate.\n\n"
        "Once you receive the monitor, please type the Service Tag in a comment "
        "(found on the back of the monitor, 7 characters like \"B24P984\").\n\n"
        "Note: Please type it out rather than attaching a photo so we can process your request quickly.\n\n"
        "This is an automated comment.\n\n"
        "Warm regards,\nEnd User Management"
    )

# ─── Jira helpers ────────────────────────────────────────────────────────────

def get_jira_creds():
    env = {**os.environ, "GOOGLE_APPLICATION_CREDENTIALS": SA_KEY}
    email = subprocess.check_output([
        GCLOUD, "secrets", "versions", "access", "latest",
        "--secret=eum-automation-jira-email", "--project=it-operations"
    ], env=env).decode().strip()
    token = subprocess.check_output([
        GCLOUD, "secrets", "versions", "access", "latest",
        "--secret=eum-automation-jira-api-token", "--project=it-operations"
    ], env=env).decode().strip()
    return email, token

def jira_auth_header(email, token):
    return "Basic " + base64.b64encode(f"{email}:{token}".encode()).decode()

def jira_get(path, creds):
    email, token = creds
    req = urllib.request.Request(
        f"{JIRA_BASE}{path}",
        headers={"Authorization": jira_auth_header(email, token), "Accept": "application/json"}
    )
    with urllib.request.urlopen(req, timeout=15) as r:
        return json.loads(r.read().decode())

def jira_post(path, data, creds):
    email, token = creds
    body = json.dumps(data).encode()
    req = urllib.request.Request(
        f"{JIRA_BASE}{path}",
        data=body,
        headers={
            "Authorization": jira_auth_header(email, token),
            "Content-Type": "application/json",
            "Accept": "application/json"
        },
        method="POST"
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            content = r.read()
            return json.loads(content) if content else {}
    except urllib.error.HTTPError as e:
        raise RuntimeError(f"Jira {path} failed: {e.code} {e.read().decode()}")

def get_ticket_info(ticket, creds):
    d = jira_get(f"/issue/{ticket}?fields=reporter,summary,customfield_10367", creds)
    r = d["fields"].get("reporter") or {}
    equipment_choice = (d["fields"].get("customfield_10367") or {}).get("value", "")
    return {
        "email":            r.get("emailAddress", ""),
        "name":             r.get("displayName", "there"),
        "account_id":       r.get("accountId", ""),
        "summary":          d["fields"].get("summary", ""),
        "equipment_choice": equipment_choice,
    }

def is_monitor_ticket(info):
    """True if Equipment Choice = Monitor Request, or summary contains 'monitor'."""
    if info["equipment_choice"] == "Monitor Request":
        return True
    return "monitor" in info["summary"].lower()

def post_shi_comment(ticket, reporter_account_id, ticket_type, creds):
    body = make_monitor_comment(reporter_account_id) if ticket_type == "monitor" else make_peripheral_comment(reporter_account_id)
    jira_post(f"/issue/{ticket}/comment", {
        "body": body,
        "properties": [{"key": "sd.public.comment", "value": {"internal": False}}]
    }, creds)

def assign_ticket(ticket, account_id, creds):
    email, token = creds
    req = urllib.request.Request(
        f"{JIRA_BASE}/issue/{ticket}/assignee",
        data=json.dumps({"accountId": account_id}).encode(),
        headers={
            "Authorization": jira_auth_header(email, token),
            "Content-Type": "application/json"
        },
        method="PUT"
    )
    try:
        with urllib.request.urlopen(req, timeout=15):
            pass
    except urllib.error.HTTPError as e:
        raise RuntimeError(f"Assign failed: {e.code} {e.read().decode()}")

def resolve_ticket(ticket, creds):
    """Resolve ticket with Done resolution."""
    transitions = jira_get(f"/issue/{ticket}/transitions", creds)
    transition_id = None
    for t in transitions.get("transitions", []):
        if t["name"].lower().startswith("resolve") or t["name"].lower() == "mark as done":
            transition_id = t["id"]
            break
    if not transition_id:
        raise RuntimeError("Could not find resolve/done transition")
    jira_post(f"/issue/{ticket}/transitions", {
        "transition": {"id": transition_id},
        "fields": {"resolution": {"name": "Done"}}
    }, creds)

def transition_to_pending(ticket, creds):
    try:
        jira_post(f"/issue/{ticket}/transitions", {
            "transition": {"id": "871"},
            "fields": {"customfield_10339": {"value": "Waiting on Customer - More Information Required"}}
        }, creds)
    except Exception as e:
        print(f"  Warning: transition failed: {e}")

# ─── State file helpers ───────────────────────────────────────────────────────

def load_state():
    if not os.path.exists(STATE_FILE):
        return {"waiting_for_service_tag": {}, "waiting_for_approval": {}, "already_notified": {}}
    with open(STATE_FILE) as f:
        try:
            return json.load(f)
        except json.JSONDecodeError:
            return {"waiting_for_service_tag": {}, "waiting_for_approval": {}, "already_notified": {}}

def save_state(state):
    tmp = STATE_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(state, f, indent=2)
    os.replace(tmp, STATE_FILE)

def add_to_waiting(ticket, email, name, account_id):
    state = load_state()
    state["waiting_for_service_tag"][ticket] = {
        "email":      email,
        "name":       name,
        "account_id": account_id,
        "added":      datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    }
    state.setdefault("already_notified", {}).pop(ticket, None)
    save_state(state)

def add_to_skip(ticket):
    state = load_state()
    state.setdefault("already_notified", {})[ticket] = {
        "reason":   "Manual skip via email action button",
        "notified": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    }
    save_state(state)

# ─── Learning system ─────────────────────────────────────────────────────────

# Hardcoded approved keywords — NEVER add these to exclusion lists
APPROVED_PERIPHERAL_KEYWORDS = {
    "keyboard", "mouse", "mice", "headset", "headphone", "charger", "adapter",
    "adaptor", "peripheral", "webcam", "dongle", "docking", "station", "usb-c",
    "hub", "logitech", "brio", "poly", "voyager", "jabra", "evolve", "engage",
    "plantronics", "blackwire", "keys", "master",
}
APPROVED_MONITOR_KEYWORDS = {
    "monitor", "display", "screen", "dell", "p3225",
}

# Stop words for keyword extraction (Process only)
STOP_WORDS = {
    "a", "an", "the", "i", "my", "me", "we", "our", "need", "needs", "needed",
    "new", "please", "request", "requesting", "for", "to", "of", "and", "or",
    "in", "on", "at", "is", "it", "its", "from", "with", "can", "get", "want",
    "would", "like", "order", "ordering", "hi", "hello", "dear", "team",
    "replacement", "replace", "broken", "old", "work", "home", "office",
    "setup", "set", "up", "not", "working", "issue", "help",
}

def load_learned():
    """Load the learned keywords file."""
    if not os.path.exists(LEARNED_FILE):
        return {"peripheral_keywords": [], "peripheral_exclusions": [],
                "monitor_keywords": [], "monitor_exclusions": [],
                "decisions": []}
    with open(LEARNED_FILE) as f:
        return json.load(f)

def save_learned(data):
    """Save learned keywords to file."""
    tmp = LEARNED_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f, indent=2)
    os.replace(tmp, LEARNED_FILE)

def extract_keywords_for_process(summary, ticket_type):
    """Extract meaningful bigrams from summary for Process learning.
    Only learns 2-word phrases — single words are too generic and catch names/noise.
    Filters out stop words AND approved keywords (those are already matched)."""
    clean = re.sub(r'[^a-zA-Z0-9\s]', '', summary.lower()).strip()
    approved = APPROVED_MONITOR_KEYWORDS if ticket_type == "monitor" else APPROVED_PERIPHERAL_KEYWORDS
    words = [w for w in clean.split() if w not in STOP_WORDS and w not in approved and len(w) >= 3]

    # Only bigrams — single words are too noisy (person names, generic terms)
    terms = set()
    for i in range(len(words) - 1):
        terms.add(f"{words[i]} {words[i+1]}")
    return list(terms)

def clean_title_for_exclusion(summary):
    """Clean the full title for exclusion matching.
    Lowercase, strip special chars, collapse whitespace."""
    clean = re.sub(r'[^a-zA-Z0-9\s]', '', summary.lower()).strip()
    return re.sub(r'\s+', ' ', clean)

def learn_from_decision(ticket, summary, action, ticket_type):
    """Record a Process/Skip decision and update keyword lists."""
    learned = load_learned()
    ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    if action == "process":
        terms = extract_keywords_for_process(summary, ticket_type)
        learned["decisions"].append({
            "ticket": ticket, "summary": summary, "action": action,
            "type": ticket_type, "learned": terms, "timestamp": ts,
        })
        # Add terms to keyword list
        key = f"{ticket_type}_keywords"
        existing = set(learned.get(key, []))
        new_terms = [t for t in terms if t not in existing]
        if new_terms:
            learned[key] = list(existing | set(new_terms))
            print(f"  LEARNED (+keywords): {new_terms}")

    elif action == "skip":
        # Store the FULL cleaned title as a single exclusion entry
        full_title = clean_title_for_exclusion(summary)
        learned["decisions"].append({
            "ticket": ticket, "summary": summary, "action": action,
            "type": ticket_type, "learned": full_title, "timestamp": ts,
        })
        key = f"{ticket_type}_exclusions"
        existing = set(learned.get(key, []))
        if full_title not in existing:
            learned[key] = list(existing | {full_title})
            print(f"  LEARNED (+exclusion title): {full_title}")

    save_learned(learned)

# ─── HTML pages ───────────────────────────────────────────────────────────────

def make_page(icon, heading, color, body_html, ticket, ticket_url):
    return f"""<!DOCTYPE html><html><head><meta charset="utf-8"><title>{heading}</title>
<style>
  body{{font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;
        display:flex;justify-content:center;align-items:center;
        min-height:100vh;margin:0;background:#f0f2f5}}
  .card{{background:#fff;border-radius:14px;padding:44px 40px;max-width:460px;
         width:90%;box-shadow:0 4px 24px rgba(0,0,0,.10);text-align:center}}
  .icon{{font-size:52px;margin-bottom:12px}}
  h1{{color:{color};margin:0 0 10px;font-size:22px}}
  p{{color:#555;line-height:1.6;margin:8px 0}}
  .badge{{background:#f0f0f0;border-radius:6px;padding:6px 16px;
           display:inline-block;font-family:monospace;font-weight:700;margin:12px 0}}
  a{{color:#0052cc;text-decoration:none}}a:hover{{text-decoration:underline}}
</style></head><body>
<div class="card">
  <div class="icon">{icon}</div>
  <h1>{heading}</h1>
  <div class="badge">{ticket}</div>
  {body_html}
  <p style="margin-top:22px"><a href="{ticket_url}" target="_blank">Open in Jira →</a></p>
</div></body></html>"""

# ─── Request handler ──────────────────────────────────────────────────────────

class Handler(http.server.BaseHTTPRequestHandler):

    def log_message(self, fmt, *args):
        print(f"[{datetime.now().strftime('%H:%M:%S')}] {fmt % args}")

    def send_html(self, code, html):
        b = html.encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        params = urllib.parse.parse_qs(parsed.query)
        ticket = (params.get("ticket") or [None])[0]

        if parsed.path == "/health":
            self.send_response(200); self.end_headers(); self.wfile.write(b"OK")
            return

        if not ticket:
            self.send_html(400, "<h1>Missing ?ticket= parameter</h1>")
            return

        ticket_url = f"{JIRA_BROWSE}/{ticket}"

        # ── PROCESS ──────────────────────────────────────────────────────────
        if parsed.path == "/process":
            try:
                print(f"ACTION: processing {ticket}")
                creds = get_jira_creds()
                info  = get_ticket_info(ticket, creds)

                ticket_type = "monitor" if is_monitor_ticket(info) else "peripheral"
                learn_from_decision(ticket, info["summary"], "process", ticket_type)

                if ticket_type == "monitor":
                    # MONITOR workflow: assign → comment → stage → pending
                    print(f"  Type: Monitor (Equipment Choice: {info['equipment_choice']})")
                    assign_ticket(ticket, DAVIDSON_ACCOUNT_ID, creds)
                    post_shi_comment(ticket, info["account_id"], "monitor", creds)
                    add_to_waiting(ticket, info["email"], info["name"], info["account_id"])
                    transition_to_pending(ticket, creds)
                    print(f"  ✓ Assigned to Davidson | Monitor SHI comment posted | staged queue updated | transitioned to Pending")
                    self.send_html(200, make_page(
                        "✅", "Monitor Ticket Processed!", "#2ea44f",
                        "<p>SHI order comment posted.<br>"
                        "Ticket added to the staged queue — automation will pick up the service tag when the monitor ships.<br>"
                        "<small>Keywords learned for next time.</small></p>",
                        ticket, ticket_url
                    ))
                else:
                    # PERIPHERAL workflow: assign → comment → resolve with Done
                    print(f"  Type: Peripheral (Equipment Choice: {info['equipment_choice']})")
                    assign_ticket(ticket, DAVIDSON_ACCOUNT_ID, creds)
                    post_shi_comment(ticket, info["account_id"], "peripheral", creds)
                    resolve_ticket(ticket, creds)
                    print(f"  ✓ Peripheral: assigned to Davidson | SHI comment posted | resolved with Done")
                    self.send_html(200, make_page(
                        "✅", "Peripheral Ticket Processed!", "#2ea44f",
                        "<p>Assigned to Davidson, SHI order comment posted, resolved with Done.<br>"
                        "<small>Keywords learned for next time.</small></p>",
                        ticket, ticket_url
                    ))
            except Exception as e:
                print(f"  ✗ Error: {e}")
                self.send_html(500, make_page(
                    "❌", "Something went wrong", "#dc2626",
                    f"<p><code>{e}</code></p>", ticket, ticket_url
                ))

        # ── SKIP ─────────────────────────────────────────────────────────────
        elif parsed.path == "/skip":
            try:
                creds = get_jira_creds()
                info = get_ticket_info(ticket, creds)
                ticket_type = "monitor" if is_monitor_ticket(info) else "peripheral"
                learn_from_decision(ticket, info["summary"], "skip", ticket_type)
                add_to_skip(ticket)
                print(f"  ✓ {ticket} flagged for manual handling")
                self.send_html(200, make_page(
                    "⏭️", "Marked as Manual", "#6b7280",
                    "<p>Automation will not send further alerts for this ticket.<br>"
                    "Handle it manually at your convenience.<br>"
                    "<small>Exclusion keywords learned for next time.</small></p>",
                    ticket, ticket_url
                ))
            except Exception as e:
                print(f"  ✗ Error: {e}")
                self.send_html(500, make_page(
                    "❌", "Something went wrong", "#dc2626",
                    f"<p><code>{e}</code></p>", ticket, ticket_url
                ))

        else:
            self.send_html(404, "<h1>Unknown action</h1>")


if __name__ == "__main__":
    server = http.server.HTTPServer(("127.0.0.1", PORT), Handler)
    print(f"Monitor Action Server — http://localhost:{PORT}")
    print(f"State file: {STATE_FILE}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("Stopped.")
