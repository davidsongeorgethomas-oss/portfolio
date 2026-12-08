#!/usr/bin/env python3
"""
ManageEngine Remote Execution Module
=====================================
API-based remote command execution on managed Windows devices.

Pipeline: Create Template → Deploy → Poll Execution Status → Read Output

Uses ManageEngine Endpoint Central REST API:
  - POST /dcapi/configuration/windows/customScript?persistAs=template  (create template)
  - POST /api/1.3/configuration/deploytemplate                         (deploy to target)
  - GET  /api/1.3/configurations/executionstatus?configid=<id>         (poll output)

Execution strategy:
  1. Batch (default): Combine all commands into one PowerShell script → single deploy → ~30s
  2. Individual (fallback): Each command as separate template+deploy → ~2-3 min

Author: Davidson George Thomas
"""

import os
import sys
import json
import time
import uuid
from datetime import datetime
from typing import Dict, Any, List, Optional

# Reuse me_core OAuth + config helpers
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, SCRIPT_DIR)

from me_core import load_config, get_access_token, get_headers, log_info, log_success, log_warn, log_error

# Try importing requests
try:
    import requests
except ImportError:
    log_error("requests library required: pip3 install requests")
    sys.exit(1)

# =============================================================================
# CONSTANTS
# =============================================================================

POLL_INTERVAL = 5       # seconds between status checks
POLL_TIMEOUT = 120      # max seconds to wait for execution
TEMPLATE_LABEL_PREFIX = "eum_diag"

# =============================================================================
# HELPER — GET AUTH
# =============================================================================

def _get_auth():
    """Load config and return (server_url, headers) tuple."""
    config = load_config('agent')
    token = get_access_token(config, 'agent')
    server_url = config.get('server_url', 'https://endpointcentral.manageengine.com')
    headers = get_headers(token)
    return server_url, headers


# =============================================================================
# SCOPE VERIFICATION
# =============================================================================

def test_api_access() -> bool:
    """Verify OAuth token has Configurations scope access.

    Returns True if the configurations API responds successfully.
    """
    server_url, headers = _get_auth()
    try:
        resp = requests.get(
            f"{server_url}/api/1.3/configurations/executionstatus",
            headers=headers,
            params={"configid": "1"},
            timeout=15,
        )
        data = resp.json()
        if data.get('status') == 'success':
            log_success("Configurations API access verified")
            return True
        else:
            log_error(f"Configurations API returned: {data}")
            return False
    except Exception as e:
        log_error(f"Configurations API test failed: {e}")
        return False


# =============================================================================
# STEP 1 — CREATE CUSTOM SCRIPT TEMPLATE
# =============================================================================

def create_single_template(command: str, cmd_id: str) -> str:
    """Create a one-time custom script template for a single command.

    Args:
        command: PowerShell command string
        cmd_id: Identifier for labeling (e.g., "disk_health")

    Returns:
        templateId string

    Raises:
        RuntimeError: If template creation fails
    """
    server_url, headers = _get_auth()
    timestamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    label = f"{TEMPLATE_LABEL_PREFIX}_{cmd_id}_{timestamp}"

    payload = {
        "description": f"EUM Diagnostics - {cmd_id}",
        "label": label,
        "platform": "windows",
        "configType": "computer",
        "collectionType": 1,
        "applyAlways": False,
        "enableRetry": False,
        "enableNotification": False,
        "configDetails": [{
            "configName": "CUSTOM_SCRIPT",
            "details": [{
                "executionType": "commandLine",
                "execFrequency": "once",
                "enableLogging": True,
                "command": command,
                "exitCodes": "0",
                "execCount": "1",
                "dependencyFiles": [],
                "arguments": "",
                "scriptId": "",
                "credentialDetails": {
                    "credentialID": "-1",
                    "credentialName": ""
                }
            }]
        }]
    }

    url = f"{server_url}/dcapi/configuration/windows/customScript?persistAs=template"
    custom_headers = dict(headers)
    custom_headers['Content-Type'] = 'application/persistWindowsCustomScript.v1+json'
    custom_headers['Accepts'] = 'application/configPersistStatus.v1+json'

    resp = requests.post(url, json=payload, headers=custom_headers, timeout=30)

    if resp.status_code != 200:
        raise RuntimeError(f"Template creation failed (HTTP {resp.status_code}): {resp.text[:300]}")

    data = resp.json()
    template_id = data.get('templateId') or data.get('template_id')
    if not template_id:
        # Some ME API versions nest it differently
        template_id = str(data.get('configDataItemId', ''))

    if not template_id:
        raise RuntimeError(f"No templateId in response: {json.dumps(data)[:300]}")

    return str(template_id)


def create_batch_template(batch_script: str) -> str:
    """Create a template for the batch PowerShell diagnostic script.

    Uses commandLine execution type with the full batch script as the command.

    Args:
        batch_script: Complete PowerShell script combining all diagnostic commands

    Returns:
        templateId string
    """
    return create_single_template(batch_script, "batch")


# =============================================================================
# STEP 2 — DEPLOY TEMPLATE TO TARGET
# =============================================================================

def deploy_template(template_id: str, computer_name: str, domain: str,
                    config_name: str = "") -> int:
    """Deploy a template to a specific computer.

    Args:
        template_id: Template ID from create step
        computer_name: Target hostname (e.g., "GT-8HV4043")
        domain: NetBIOS domain (e.g., "WORKGROUP")
        config_name: Optional config name (auto-generated if empty)

    Returns:
        colln_id (configuration collection ID) for polling

    Raises:
        RuntimeError: If deployment fails
    """
    server_url, headers = _get_auth()
    timestamp = datetime.now().strftime("%Y%m%d_%H%M%S")

    if not config_name:
        config_name = f"eum_diag_{computer_name}_{timestamp}"

    payload = {
        "templateid": str(template_id),
        "os": "windows",
        "config_name": config_name,
        "config_desc": "EUM Diagnostics - read-only",
        "targets": [{
            "filter": {
                "values": [{
                    "domain": domain,
                    "value": computer_name
                }],
                "type": "computer"
            },
            "domains": [domain]
        }]
    }

    url = f"{server_url}/api/1.3/configuration/deploytemplate"
    resp = requests.post(url, json=payload, headers=headers, timeout=30)

    if resp.status_code != 200:
        raise RuntimeError(f"Deploy failed (HTTP {resp.status_code}): {resp.text[:300]}")

    data = resp.json()

    # Extract colln_id from response
    colln_id = data.get('colln_id')
    if not colln_id:
        msg_resp = data.get('message_response', {})
        colln_id = msg_resp.get('colln_id') or msg_resp.get('configid')

    if not colln_id:
        raise RuntimeError(f"No colln_id in deploy response: {json.dumps(data)[:300]}")

    config_status = data.get('config_status', msg_resp.get('config_status', 'unknown') if isinstance(data.get('message_response'), dict) else 'unknown')
    log_info(f"Deployed config {colln_id} — status: {config_status}")

    return int(colln_id)


# =============================================================================
# STEP 3 — POLL EXECUTION STATUS
# =============================================================================

def poll_execution_status(colln_id: int, computer_name: str = "",
                          timeout: int = POLL_TIMEOUT) -> dict:
    """Poll execution status until complete or timeout.

    Args:
        colln_id: Configuration collection ID from deploy step
        computer_name: Optional hostname to filter results
        timeout: Max seconds to wait (default 120)

    Returns:
        Dict with keys: status, remarks, label, raw_record

    Raises:
        TimeoutError: If execution doesn't complete within timeout
        RuntimeError: If polling fails
    """
    server_url, headers = _get_auth()
    url = f"{server_url}/api/1.3/configurations/executionstatus"
    start_time = time.time()

    while True:
        elapsed = time.time() - start_time
        if elapsed > timeout:
            raise TimeoutError(f"Execution did not complete within {timeout}s for config {colln_id}")

        try:
            resp = requests.get(
                url,
                headers=headers,
                params={"configid": str(colln_id)},
                timeout=15,
            )
            data = resp.json()

            if data.get('status') != 'success':
                raise RuntimeError(f"Poll failed: {json.dumps(data)[:300]}")

            records = data.get('message_response', {}).get('executionstatus', [])

            # Find the record for our target computer
            target_record = None
            for rec in records:
                rec_name = rec.get('computer_name', rec.get('resource_name', ''))
                if computer_name and rec_name.lower() == computer_name.lower():
                    target_record = rec
                    break
            # If no match by name, use first record
            if not target_record and records:
                target_record = records[0]

            if target_record:
                label = target_record.get('label', '')
                status_code = str(target_record.get('status', ''))
                remarks = target_record.get('remarks', target_record.get('remarks_en', ''))

                # Check if execution is complete
                # Status "2" = yet to apply, others = done or failed
                # Label "dc.db.config.status.yet_to_apply" = still pending
                pending_labels = [
                    'dc.db.config.status.yet_to_apply',
                    'dc.db.config.status.in_progress',
                ]
                if label not in pending_labels and status_code != '2':
                    log_success(f"Execution complete — status={status_code}, label={label}")
                    return {
                        'status': status_code,
                        'label': label,
                        'remarks': remarks,
                        'raw_record': target_record,
                    }

            log_info(f"  Waiting... ({int(elapsed)}s / {timeout}s)")

        except (TimeoutError, RuntimeError):
            raise
        except Exception as e:
            log_warn(f"  Poll error (retrying): {e}")

        time.sleep(POLL_INTERVAL)


# =============================================================================
# CLEANUP
# =============================================================================

def cleanup_template(template_id: str) -> None:
    """Delete a template after use to avoid clutter. Best-effort, never raises."""
    try:
        server_url, headers = _get_auth()
        url = f"{server_url}/dcapi/configuration/windows/customScript/{template_id}"
        requests.delete(url, headers=headers, timeout=10)
    except Exception:
        pass  # Cleanup is best-effort


def cleanup_config(colln_id: int) -> None:
    """Delete a deployed configuration. Best-effort, never raises."""
    try:
        server_url, headers = _get_auth()
        url = f"{server_url}/api/1.3/configuration/{colln_id}"
        requests.delete(url, headers=headers, timeout=10)
    except Exception:
        pass


# =============================================================================
# BATCH POWERSHELL SCRIPT BUILDER
# =============================================================================

def build_batch_script(commands: List[Dict]) -> str:
    """Build a single PowerShell script that runs all diagnostic commands and outputs JSON.

    Args:
        commands: List of dicts with 'id', 'name', 'command' keys

    Returns:
        PowerShell script string
    """
    # Build the commands hashtable entries
    cmd_entries = []
    for cmd in commands:
        # Escape single quotes in command for embedding in PS hashtable
        escaped_cmd = cmd['command'].replace("'", "''")
        cmd_entries.append(f'    "{cmd["id"]}" = \'{escaped_cmd}\'')

    commands_block = "\n".join(cmd_entries)

    script = f"""$results = @{{}}
$commands = @{{
{commands_block}
}}
foreach ($id in $commands.Keys) {{
    try {{
        $output = Invoke-Expression $commands[$id] | Out-String
        $results[$id] = $output.Trim()
    }} catch {{
        $results[$id] = "ERROR: $_"
    }}
}}
$results | ConvertTo-Json -Depth 3 -Compress"""

    return script


def parse_batch_output(raw_output: str, commands: List[Dict]) -> Dict[str, Any]:
    """Parse JSON output from batch script into ps_results format.

    Args:
        raw_output: Raw stdout from batch execution (should be JSON)
        commands: Original command list for metadata

    Returns:
        Dict[str, Dict] matching execute_powershell_commands() format
    """
    results = {}
    cmd_map = {cmd['id']: cmd for cmd in commands}

    try:
        parsed = json.loads(raw_output.strip())
    except json.JSONDecodeError:
        # If JSON parse fails, try to extract partial JSON
        # Sometimes output has extra text before/after the JSON
        json_start = raw_output.find('{')
        json_end = raw_output.rfind('}') + 1
        if json_start >= 0 and json_end > json_start:
            try:
                parsed = json.loads(raw_output[json_start:json_end])
            except json.JSONDecodeError:
                raise ValueError(f"Cannot parse batch output as JSON: {raw_output[:200]}...")
        else:
            raise ValueError(f"No JSON found in batch output: {raw_output[:200]}...")

    for cmd_id, output in parsed.items():
        cmd = cmd_map.get(cmd_id, {})
        output_str = str(output) if output is not None else ''
        is_error = output_str.startswith('ERROR:')

        results[cmd_id] = {
            'name': cmd.get('name', cmd_id),
            'status': 'error' if is_error else 'executed',
            'output': output_str,
            'command': cmd.get('command', ''),
        }

    # Fill in any commands that didn't appear in the output
    for cmd in commands:
        if cmd['id'] not in results:
            results[cmd['id']] = {
                'name': cmd['name'],
                'status': 'error',
                'output': '[No output returned from batch execution]',
                'command': cmd['command'],
            }

    return results


# =============================================================================
# EXECUTION STRATEGIES
# =============================================================================

def execute_batch(computer_name: str, domain: str,
                  commands: List[Dict], dry_run: bool = True) -> Dict[str, Any]:
    """Execute all commands as a single batch script via API.

    This is the fast path (~30s): builds one PowerShell script with all commands,
    creates one template, deploys once, polls once.

    Args:
        computer_name: Target hostname
        domain: NetBIOS domain
        commands: List of command dicts
        dry_run: If True, show what would happen without executing

    Returns:
        Dict[str, Dict] matching execute_powershell_commands() format
    """
    if dry_run:
        results = {}
        log_info(f"[DRY RUN] Would execute {len(commands)} commands via API batch on {computer_name}")
        for cmd in commands:
            log_info(f"  - {cmd['name']}: {cmd['command'][:80]}...")
            results[cmd['id']] = {
                'name': cmd['name'],
                'status': 'dry_run',
                'output': '[DRY RUN — command not executed]',
                'command': cmd['command'],
            }
        return results

    # Build batch script
    log_info(f"Building batch script with {len(commands)} commands...")
    batch_script = build_batch_script(commands)

    # Step 1: Create template
    log_info("Creating diagnostic template...")
    template_id = create_single_template(batch_script, "batch")
    log_success(f"Template created: {template_id}")

    try:
        # Step 2: Deploy
        log_info(f"Deploying to {computer_name} (domain: {domain})...")
        colln_id = deploy_template(template_id, computer_name, domain)
        log_success(f"Deployed — config ID: {colln_id}")

        # Step 3: Poll
        log_info("Waiting for execution to complete...")
        result = poll_execution_status(colln_id, computer_name)

        # Parse output
        remarks = result.get('remarks', '')
        if remarks:
            log_info(f"Raw output length: {len(remarks)} chars")
            return parse_batch_output(remarks, commands)
        else:
            raise RuntimeError("Execution completed but no output (remarks) returned")

    finally:
        # Cleanup
        cleanup_template(template_id)


def execute_individual(computer_name: str, domain: str,
                       commands: List[Dict], dry_run: bool = True) -> Dict[str, Any]:
    """Execute commands individually via API (fallback path).

    Each command gets its own template → deploy → poll cycle.
    Slower (~2-3 min) but provides partial results if some commands fail.

    Args:
        computer_name: Target hostname
        domain: NetBIOS domain
        commands: List of command dicts
        dry_run: If True, show what would happen without executing

    Returns:
        Dict[str, Dict] matching execute_powershell_commands() format
    """
    results = {}

    if dry_run:
        log_info(f"[DRY RUN] Would execute {len(commands)} commands individually via API on {computer_name}")
        for cmd in commands:
            log_info(f"  - {cmd['name']}: {cmd['command'][:80]}...")
            results[cmd['id']] = {
                'name': cmd['name'],
                'status': 'dry_run',
                'output': '[DRY RUN — command not executed]',
                'command': cmd['command'],
            }
        return results

    for i, cmd in enumerate(commands, 1):
        cmd_id = cmd['id']
        cmd_name = cmd['name']
        cmd_text = cmd['command']

        log_info(f"[{i}/{len(commands)}] {cmd_name}...")

        try:
            # Create template
            template_id = create_single_template(cmd_text, cmd_id)

            try:
                # Deploy
                config_name = f"eum_diag_{computer_name}_{cmd_id}"
                colln_id = deploy_template(template_id, computer_name, domain,
                                           config_name=config_name)

                # Poll
                result = poll_execution_status(colln_id, computer_name, timeout=60)
                remarks = result.get('remarks', '')

                results[cmd_id] = {
                    'name': cmd_name,
                    'status': 'executed',
                    'output': remarks if remarks else '[No output]',
                    'command': cmd_text,
                }
                log_success(f"  {cmd_name} — OK ({len(remarks)} chars)")

            finally:
                cleanup_template(template_id)

        except TimeoutError:
            log_warn(f"  {cmd_name} — TIMEOUT")
            results[cmd_id] = {
                'name': cmd_name,
                'status': 'timeout',
                'output': '[TIMEOUT — command did not complete in time]',
                'command': cmd_text,
            }

        except Exception as e:
            log_warn(f"  {cmd_name} — ERROR: {e}")
            results[cmd_id] = {
                'name': cmd_name,
                'status': 'error',
                'output': f'[ERROR: {str(e)}]',
                'command': cmd_text,
            }

    return results


# =============================================================================
# MAIN ENTRY POINT — DROP-IN REPLACEMENT
# =============================================================================

def execute_remote_commands(commands: List[Dict], computer_name: str,
                            domain: str, dry_run: bool = True) -> Dict[str, Any]:
    """Execute diagnostic commands remotely via ManageEngine API.

    Drop-in replacement for execute_powershell_commands().
    Tries batch execution first (fast), falls back to individual (resilient).

    Args:
        commands: List of dicts with 'id', 'name', 'command', 'timeout' keys
        computer_name: Target hostname (e.g., "GT-8HV4043")
        domain: NetBIOS domain name (e.g., "WORKGROUP")
        dry_run: If True, show what would happen without executing

    Returns:
        Dict[str, Dict] — keyed by cmd_id, each value has:
            name: str       — Human-readable command name
            status: str     — 'executed', 'dry_run', 'timeout', 'error'
            output: str     — Command output text
            command: str    — Original PowerShell command
    """
    if dry_run:
        return execute_batch(computer_name, domain, commands, dry_run=True)

    # Try batch first (fast ~30s)
    try:
        log_info("Attempting batch execution via API...")
        return execute_batch(computer_name, domain, commands, dry_run=False)
    except Exception as batch_err:
        log_warn(f"Batch execution failed: {batch_err}")
        log_info("Falling back to individual command execution...")

    # Fallback to individual (slower but resilient)
    return execute_individual(computer_name, domain, commands, dry_run=False)


# =============================================================================
# CLI TEST INTERFACE
# =============================================================================

def _test_single_command(hostname: str, command: str):
    """Test helper: run a single command on a device."""
    from me_core import ensure_cache, find_agent_device

    cache = ensure_cache(silent=True)
    device = find_agent_device(hostname, cache)

    if not device:
        log_error(f"Device '{hostname}' not found in ME cache")
        sys.exit(1)

    computer_name = device.get('resource_name', hostname)
    domain = device.get('domain_netbios_name', 'WORKGROUP')

    log_info(f"Target: {computer_name} (domain: {domain})")
    log_info(f"Command: {command}")

    # Create template
    template_id = create_single_template(command, "test")
    log_success(f"Template: {template_id}")

    try:
        # Deploy
        colln_id = deploy_template(template_id, computer_name, domain)
        log_success(f"Deployed: config {colln_id}")

        # Poll
        result = poll_execution_status(colln_id, computer_name)
        print(f"\n{'='*60}")
        print(f"Status: {result.get('status')}")
        print(f"Label: {result.get('label')}")
        print(f"Output:\n{result.get('remarks', '[no output]')}")
        print(f"{'='*60}")

    finally:
        cleanup_template(template_id)


if __name__ == '__main__':
    import argparse

    parser = argparse.ArgumentParser(description="ManageEngine Remote Execution (API)")
    parser.add_argument('--hostname', '-H', required=True, help='Target device hostname')
    parser.add_argument('--command', '-c', help='Single command to execute (test mode)')
    parser.add_argument('--test', action='store_true', help='Run in test mode')
    parser.add_argument('--verify-scope', action='store_true', help='Verify API scope access')

    args = parser.parse_args()

    if args.verify_scope:
        ok = test_api_access()
        sys.exit(0 if ok else 1)

    if args.test and args.command:
        _test_single_command(args.hostname, args.command)
    else:
        parser.print_help()
