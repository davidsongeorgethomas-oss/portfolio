#!/usr/bin/env python3
"""
BigQuery integration for ManageEngine agent compliance checking.
Queries security agent tracking and endpoint device tables.
"""

import os
import json
import subprocess
from typing import Optional, Dict, Any

import platform
_arch = "macos-arm64" if platform.system() == "Darwin" else "linux-amd64"
CLI_BIGQUERY = os.path.expanduser(
    f"~/.claude/skills/cli-bigquery/bin/cli-bigquery-{_arch}"
)

# BigQuery table references
BQ_AGENT_PROJECT = "geotab-securityops-prod"
BQ_AGENT_TABLE = "security_agent_tracking.workstation_agent_monitoring"

BQ_ENDPOINT_PROJECT = "geotab-it-test"
BQ_ENDPOINT_TABLE = "ManageEngine_EU.EndpointDevices"

# BQ queries can take 15-25s on cold start
BQ_TIMEOUT = 30


def _run_bq(project: str, sql: str) -> Optional[Dict[str, Any]]:
    """Run a BigQuery query via cli-bigquery and return parsed JSON.

    Returns parsed {"count": N, "rows": [...]} or None on any failure.
    Never raises.
    """
    if not os.path.exists(CLI_BIGQUERY):
        return None

    try:
        result = subprocess.run(
            [CLI_BIGQUERY, "bq_query", project, sql, "--json"],
            capture_output=True,
            text=True,
            timeout=BQ_TIMEOUT,
        )
        if result.returncode != 0:
            return None

        output = result.stdout.strip()
        if not output:
            return None

        return json.loads(output)
    except (subprocess.TimeoutExpired, json.JSONDecodeError, OSError):
        return None


def check_bq_available() -> bool:
    """Fast liveness check - can we reach BigQuery?"""
    result = _run_bq(BQ_AGENT_PROJECT, "SELECT 1 AS ok")
    if result and result.get("count", 0) > 0:
        return True
    return False


def get_agent_status_from_bq(
    serial: Optional[str] = None, hostname: Optional[str] = None
) -> Optional[Dict[str, Any]]:
    """Query workstation_agent_monitoring for agent presence.

    Looks up by serial (without GT- prefix) OR hostname (with GT- prefix)
    across all agent hostname columns.

    Returns dict with agent hostname values (non-null = installed) or None.
    """
    conditions = []

    if serial:
        # Strip GT- prefix for serial lookup; data stored as uppercase
        clean_serial = serial.upper().replace("GT-", "")
        # Sanitize: only allow alphanumeric, dash, underscore
        clean_serial = ''.join(c for c in clean_serial if c.isalnum() or c in '-_')
        conditions.append(f"serial_number = '{clean_serial}'")

    if hostname:
        # Hostname columns use the GT- prefixed name; data stored as GT-XXXX
        clean_host = hostname.upper()
        if not clean_host.startswith("GT-"):
            clean_host = f"GT-{clean_host}"
        # Sanitize: only allow alphanumeric, dash, underscore
        clean_host = ''.join(c for c in clean_host if c.isalnum() or c in '-_')
        conditions.append(
            f"(crowdstrike_hostname = '{clean_host}'"
            f" OR manageengine_hostname = '{clean_host}'"
            f" OR myagent_hostname_reporting = '{clean_host}'"
            f" OR osquery_hostname_reporting = '{clean_host}'"
            f" OR duo_hostname_installed = '{clean_host}')"
        )

    if not conditions:
        return None

    where = " OR ".join(conditions)

    sql = (
        f"SELECT serial_number, "
        f"crowdstrike_hostname, manageengine_hostname, "
        f"myagent_hostname_reporting, osquery_hostname_reporting, "
        f"duo_hostname_installed "
        f"FROM {BQ_AGENT_TABLE} "
        f"WHERE {where} "
        f"LIMIT 1"
    )

    data = _run_bq(BQ_AGENT_PROJECT, sql)
    if not data or data.get("count", 0) == 0:
        return None

    row = data["rows"][0]
    return {
        "serial_number": row.get("serial_number"),
        "crowdstrike_hostname": row.get("crowdstrike_hostname"),
        "manageengine_hostname": row.get("manageengine_hostname"),
        "myagent_hostname_reporting": row.get("myagent_hostname_reporting"),
        "osquery_hostname_reporting": row.get("osquery_hostname_reporting"),
        "duo_hostname_installed": row.get("duo_hostname_installed"),
    }


# ME agent status code mapping
_ME_STATUS_MAP = {
    32: "Active",
    0: "Inactive",
    33: "Pending",
}


def get_me_details_from_bq(hostname: str) -> Optional[Dict[str, Any]]:
    """Query EndpointDevices for ME agent version, status, model, last contact.

    Returns dict with me_version, me_status, last_contact, device_model or None.
    """
    clean_host = hostname.upper()
    if not clean_host.startswith("GT-"):
        clean_host = f"GT-{clean_host}"
    # Sanitize: only allow alphanumeric, dash, underscore
    clean_host = ''.join(c for c in clean_host if c.isalnum() or c in '-_')

    sql = (
        f"SELECT RESOURCE_NAME, AGENT_VERSION, AGENT_STATUS, "
        f"AGENT_LAST_CONTACT_TIME, DEVICE_MODEL, "
        f"disk_total_gb, disk_used_gb, disk_percent_used, "
        f"memory_mb, processor, device_manufacturer, "
        f"warranty_expiry_date "
        f"FROM {BQ_ENDPOINT_TABLE} "
        f"WHERE RESOURCE_NAME = '{clean_host}' "
        f"ORDER BY AGENT_LAST_CONTACT_TIME DESC "
        f"LIMIT 1"
    )

    data = _run_bq(BQ_ENDPOINT_PROJECT, sql)
    if not data or data.get("count", 0) == 0:
        return None

    row = data["rows"][0]

    # Decode agent status
    raw_status = row.get("AGENT_STATUS")
    if raw_status is not None:
        try:
            status_code = int(raw_status)
            status_label = _ME_STATUS_MAP.get(status_code, f"Unknown({status_code})")
        except (ValueError, TypeError):
            status_label = str(raw_status)
    else:
        status_label = "Unknown"

    return {
        "resource_name": row.get("RESOURCE_NAME"),
        "me_version": row.get("AGENT_VERSION"),
        "me_status": status_label,
        "last_contact": row.get("AGENT_LAST_CONTACT_TIME"),
        "device_model": row.get("DEVICE_MODEL"),
        "disk_total_gb": row.get("disk_total_gb"),
        "disk_used_gb": row.get("disk_used_gb"),
        "disk_percent_used": row.get("disk_percent_used"),
        "memory_mb": row.get("memory_mb"),
        "processor": row.get("processor"),
        "device_manufacturer": row.get("device_manufacturer"),
        "warranty_expiry_date": row.get("warranty_expiry_date"),
    }
