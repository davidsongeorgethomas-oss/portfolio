#!/usr/bin/env python3
"""
ManageEngine Core Library
Shared functions for OAuth, caching, and device lookups.
Optimized with parallel fetching for speed.
"""

import os
import sys
import json
import time
import requests
from datetime import datetime, timedelta
from concurrent.futures import ThreadPoolExecutor, as_completed
from typing import Optional, Dict, Any, Tuple

# Suppress SSL warnings (urllib3 only)
import urllib3
urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)

# =============================================================================
# CONFIGURATION
# =============================================================================

CONFIG_DIR = os.path.expanduser("~/.config/manage-engine")
AGENT_CONFIG_FILE = os.path.join(CONFIG_DIR, "config.json")
MDM_CONFIG_FILE = os.path.join(CONFIG_DIR, "mdm_config.json")
CACHE_FILE = os.path.join(CONFIG_DIR, "device_cache.json")
CACHE_EXPIRY_HOURS = 24

# CLI tool paths
CLI_CHROME = os.path.expanduser("~/.claude/skills/cli-chrome/bin/cli-chrome-darwin-arm64")

# Required agents for compliance checking
REQUIRED_AGENTS = [
    {
        'name': 'CrowdStrike Falcon',
        'bq_field': 'crowdstrike_hostname',
        'search_terms': ['crowdstrike', 'falcon sensor', 'csfalcon', 'falcon'],
    },
    {
        'name': 'ManageEngine UEMS',
        'bq_field': 'manageengine_hostname',
        'search_terms': ['manageengine', 'desktop central', 'endpoint central', 'uems agent', 'dcagent', 'desktopcentral'],
    },
    {
        'name': 'Geotab MyAgent',
        'bq_field': 'myagent_hostname_reporting',
        'search_terms': ['myagent', 'geotab agent', 'geotab myagent'],
    },
    {
        'name': 'OSQuery',
        'bq_field': 'osquery_hostname_reporting',
        'search_terms': ['osquery', 'osqueryd', 'osquery daemon'],
    },
    {
        'name': 'Duo',
        'bq_field': 'duo_hostname_installed',
        'search_terms': [],
        'bq_only': True,
    },
]

# =============================================================================
# LOGGING
# =============================================================================

def log_info(msg: str) -> None:
    print(f"\033[0;34mINFO\033[0m  {msg}")

def log_success(msg: str) -> None:
    print(f"\033[0;32mOK\033[0m    {msg}")

def log_warn(msg: str) -> None:
    print(f"\033[1;33mWARN\033[0m  {msg}")

def log_error(msg: str) -> None:
    print(f"\033[0;31mERROR\033[0m {msg}")

def log_dry(msg: str) -> None:
    print(f"\033[0;35mDRY\033[0m   {msg}")

# =============================================================================
# CONFIGURATION LOADING
# =============================================================================

def load_config(config_type: str = 'agent') -> Dict[str, Any]:
    """Load configuration file.

    Args:
        config_type: 'agent' for Endpoint Central, 'mdm' for MDM

    Returns:
        Configuration dictionary
    """
    config_file = MDM_CONFIG_FILE if config_type == 'mdm' else AGENT_CONFIG_FILE

    if not os.path.exists(config_file):
        log_error(f"Configuration not found: {config_file}")
        log_info("Run: me setup")
        sys.exit(1)

    with open(config_file, 'r') as f:
        return json.load(f)

def save_config(config: Dict[str, Any], config_type: str = 'agent') -> None:
    """Save configuration file."""
    config_file = MDM_CONFIG_FILE if config_type == 'mdm' else AGENT_CONFIG_FILE
    os.makedirs(CONFIG_DIR, exist_ok=True)
    with open(config_file, 'w') as f:
        json.dump(config, f, indent=4)

# =============================================================================
# OAUTH TOKEN MANAGEMENT
# =============================================================================

def get_access_token(config: Dict[str, Any], config_type: str = 'agent',
                     silent: bool = True, force_refresh: bool = False) -> str:
    """Get or refresh OAuth access token.

    Args:
        config: Configuration dictionary
        config_type: 'agent' or 'mdm'
        silent: Suppress output
        force_refresh: Force token refresh

    Returns:
        Valid access token
    """
    # Check if existing token is still valid
    if not force_refresh and 'access_token' in config and 'expires_at' in config:
        if time.time() < config['expires_at'] - 60:
            return config['access_token']

    if not silent:
        log_info("Refreshing OAuth token...")

    auth_url = config.get('auth_url', 'https://accounts.zoho.com/oauth/v2/token')

    params = {
        'client_id': config['client_id'],
        'client_secret': config['client_secret'],
        'refresh_token': config['refresh_token'],
        'grant_type': 'refresh_token'
    }

    try:
        response = requests.post(auth_url, data=params, timeout=30)
        response.raise_for_status()
        data = response.json()

        access_token = data.get('access_token')
        expires_in = data.get('expires_in', 3600)

        if not access_token:
            log_error(f"Failed to get token: {data}")
            sys.exit(1)

        # Update config with new token
        config['access_token'] = access_token
        config['expires_at'] = time.time() + int(expires_in)
        save_config(config, config_type)

        if not silent:
            log_success("Token refreshed")

        return access_token

    except Exception as e:
        log_error(f"Token refresh failed: {e}")
        sys.exit(1)

def get_headers(token: str) -> Dict[str, str]:
    """Get API request headers."""
    return {
        'Authorization': f'Zoho-oauthtoken {token}',
        'Content-Type': 'application/json'
    }

# =============================================================================
# CACHE MANAGEMENT
# =============================================================================

OLD_CACHE_FILE = os.path.join(CONFIG_DIR, "computer_cache.json")

def load_cache() -> Optional[Dict[str, Any]]:
    """Load device cache from disk. Falls back to old cache format if needed."""
    # Try new unified cache first
    if os.path.exists(CACHE_FILE):
        try:
            with open(CACHE_FILE, 'r') as f:
                cache = json.load(f)
            cached_time = datetime.fromisoformat(cache.get('cached_at', '2000-01-01'))
            if datetime.now() - cached_time < timedelta(hours=CACHE_EXPIRY_HOURS):
                return cache
        except:
            pass

    # Fall back to old cache format (computer_cache.json)
    if os.path.exists(OLD_CACHE_FILE):
        try:
            with open(OLD_CACHE_FILE, 'r') as f:
                old_cache = json.load(f)
            cached_time = datetime.fromisoformat(old_cache.get('cached_at', '2000-01-01'))
            if datetime.now() - cached_time < timedelta(hours=CACHE_EXPIRY_HOURS):
                # Convert old format to new format
                return {
                    'cached_at': old_cache.get('cached_at'),
                    'agent_devices': old_cache.get('computers', {}),
                    'mdm_devices': {}
                }
        except:
            pass

    return None

def save_cache(cache: Dict[str, Any]) -> None:
    """Save device cache to disk."""
    os.makedirs(CONFIG_DIR, exist_ok=True)
    with open(CACHE_FILE, 'w') as f:
        json.dump(cache, f)

def get_cache_age() -> Optional[str]:
    """Get human-readable cache age."""
    cache = load_cache()
    if not cache:
        return None

    cached_time = datetime.fromisoformat(cache.get('cached_at', '2000-01-01'))
    age = datetime.now() - cached_time

    if age.total_seconds() < 60:
        return f"{int(age.total_seconds())}s ago"
    elif age.total_seconds() < 3600:
        return f"{int(age.total_seconds() / 60)}m ago"
    else:
        return f"{int(age.total_seconds() / 3600)}h ago"

# =============================================================================
# PARALLEL PAGE FETCHING
# =============================================================================

def fetch_agent_page(page: int, url: str, headers: Dict[str, str]) -> Tuple[int, list]:
    """Fetch a single page of Agent devices."""
    try:
        params = {'page': page}
        response = requests.get(url, headers=headers, params=params, timeout=30)
        response.raise_for_status()

        text = response.text.strip()
        if not text.startswith('{'):
            return (page, [])

        data = json.loads(text)
        computers = data.get('message_response', {}).get('computers', [])
        return (page, computers)
    except:
        return (page, [])

def fetch_mdm_page(url: str, headers: Dict[str, str]) -> Tuple[str, list, Optional[str]]:
    """Fetch a single page of MDM devices."""
    try:
        response = requests.get(url, headers=headers, timeout=30)

        if response.status_code != 200:
            return (url, [], None)

        data = response.json()
        devices = data.get('devices', [])
        next_url = data.get('paging', {}).get('next')
        return (url, devices, next_url)
    except:
        return (url, [], None)

def build_agent_cache(silent: bool = False) -> Dict[str, Any]:
    """Build cache of Agent/Endpoint Central devices with parallel fetching."""
    config = load_config('agent')
    token = get_access_token(config, 'agent', silent=True, force_refresh=True)

    url = f"{config['server_url']}/api/1.4/som/computers"
    headers = get_headers(token)

    # First, get total count
    try:
        response = requests.get(url, headers=headers, params={'page': 1}, timeout=30)
        data = json.loads(response.text)
        total = data.get('message_response', {}).get('total', 0)
        limit = data.get('message_response', {}).get('limit', 100)
        total_pages = (total + limit - 1) // limit
    except:
        total_pages = 50  # Fallback

    if not silent:
        log_info(f"[Agent] Fetching {total} devices ({total_pages} pages)...")

    devices_dict = {}

    # Parallel fetch all pages
    with ThreadPoolExecutor(max_workers=10) as executor:
        futures = {
            executor.submit(fetch_agent_page, page, url, headers): page
            for page in range(1, total_pages + 1)
        }

        completed = 0
        for future in as_completed(futures):
            page, computers = future.result()
            completed += 1

            for comp in computers:
                resource_id = comp.get('resource_id')
                c_name = comp.get('computer_name', '').lower()
                r_name = comp.get('resource_name', '').lower()
                serial = comp.get('serial_number', '').lower()

                # Store by multiple keys for fast lookup
                if c_name:
                    devices_dict[c_name] = comp
                if r_name and r_name != c_name:
                    devices_dict[r_name] = comp
                if serial and serial not in ['n/a', 'na', '', 'none']:
                    devices_dict[serial] = comp
                devices_dict[str(resource_id)] = comp

            if not silent and completed % 10 == 0:
                print(f"\r[Agent] {completed}/{total_pages} pages...", end='', flush=True)

    if not silent:
        print(f"\r[Agent] Cached {len(devices_dict)} entries from {total} devices")

    return devices_dict

def build_mdm_cache(silent: bool = False) -> Dict[str, Any]:
    """Build cache of MDM devices with parallel fetching."""
    config = load_config('mdm')
    token = get_access_token(config, 'mdm', silent=True, force_refresh=True)

    base_url = "https://mdm.manageengine.com/api/v1/mdm/devices"
    headers = get_headers(token)

    # First, get total count and collect all page URLs
    try:
        response = requests.get(base_url, headers=headers, timeout=30)
        data = response.json()

        if 'error_code' in data:
            log_error(f"MDM API error: {data.get('error_description')}")
            return {}

        total = int(data.get('metadata', {}).get('total_record_count', 0))
        devices = data.get('devices', [])
        next_url = data.get('paging', {}).get('next')
    except Exception as e:
        log_error(f"MDM API failed: {e}")
        return {}

    if not silent:
        total_pages = (total + 49) // 50
        log_info(f"[MDM] Fetching {total} devices (~{total_pages} pages)...")

    devices_dict = {}

    skipped = 0

    # Process first page
    for device in devices:
        # Skip removed/retired devices
        is_removed = device.get('is_removed') in [True, 'true', 'True', 'TRUE', 1, '1']
        if is_removed:
            skipped += 1
            continue

        serial = device.get('serial_number', '').lower()
        device_id = str(device.get('device_id', ''))
        device_name = device.get('device_name', '').lower()

        if serial:
            devices_dict[serial] = device
        if device_id:
            devices_dict[device_id] = device
        if device_name:
            devices_dict[device_name] = device

    # Collect remaining URLs by following pagination
    page_urls = []
    current_url = next_url

    while current_url:
        page_urls.append(current_url)
        # Quick fetch to get next URL
        try:
            resp = requests.get(current_url, headers=headers, timeout=30)
            data = resp.json()
            current_url = data.get('paging', {}).get('next')
        except:
            break

        if not silent and len(page_urls) % 25 == 0:
            print(f"\r[MDM] Discovering pages: {len(page_urls)}...", end='', flush=True)

    if not silent:
        print(f"\r[MDM] Fetching {len(page_urls) + 1} pages in parallel...")

    # Now parallel fetch all discovered pages
    with ThreadPoolExecutor(max_workers=10) as executor:
        futures = {
            executor.submit(fetch_mdm_page, url, headers): url
            for url in page_urls
        }

        for future in as_completed(futures):
            _, devices, _ = future.result()
            for device in devices:
                # Skip removed/retired devices
                is_removed = device.get('is_removed') in [True, 'true', 'True', 'TRUE', 1, '1']
                if is_removed:
                    skipped += 1
                    continue

                serial = device.get('serial_number', '').lower()
                device_id = str(device.get('device_id', ''))
                device_name = device.get('device_name', '').lower()

                if serial:
                    devices_dict[serial] = device
                if device_id:
                    devices_dict[device_id] = device
                if device_name:
                    devices_dict[device_name] = device

    if not silent:
        log_success(f"[MDM] Cached {len(devices_dict)} active entries ({skipped} removed devices skipped)")

    return devices_dict

def build_full_cache(silent: bool = False) -> Dict[str, Any]:
    """Build complete cache for both Agent and MDM devices."""
    if not silent:
        log_info("Building device cache (this may take 15-30 seconds)...")

    start_time = time.time()

    agent_devices = build_agent_cache(silent=silent)
    mdm_devices = build_mdm_cache(silent=silent)

    cache = {
        'cached_at': datetime.now().isoformat(),
        'agent_devices': agent_devices,
        'mdm_devices': mdm_devices,
    }

    save_cache(cache)

    elapsed = time.time() - start_time
    if not silent:
        log_success(f"Cache built in {elapsed:.1f}s")

    return cache

def ensure_cache(silent: bool = False) -> Dict[str, Any]:
    """Ensure cache exists and is valid, building if necessary."""
    cache = load_cache()

    if cache is None:
        cache = build_full_cache(silent=silent)
    elif not silent:
        age = get_cache_age()
        log_info(f"Using cached data ({age})")

    return cache

# =============================================================================
# DEVICE LOOKUP
# =============================================================================

def find_device(search_term: str, cache: Optional[Dict[str, Any]] = None,
                source: str = 'both') -> Tuple[Optional[Dict], str]:
    """Find a device by name, serial, or ID.

    Args:
        search_term: Computer name, serial number, or resource ID
        cache: Optional pre-loaded cache
        source: 'agent', 'mdm', or 'both'

    Returns:
        Tuple of (device_dict, source_type) or (None, '')
    """
    if cache is None:
        cache = ensure_cache(silent=True)

    search = search_term.lower().strip()

    # Try Agent devices
    if source in ['agent', 'both']:
        agent_devices = cache.get('agent_devices', {})

        # Exact match
        if search in agent_devices:
            return (agent_devices[search], 'agent')

        # Try with GT- prefix
        if not search.startswith('gt-'):
            gt_search = f"gt-{search}"
            if gt_search in agent_devices:
                return (agent_devices[gt_search], 'agent')

        # Partial match
        for key, device in agent_devices.items():
            if search in key:
                return (device, 'agent')

    # Try MDM devices
    if source in ['mdm', 'both']:
        mdm_devices = cache.get('mdm_devices', {})

        # Exact match
        if search in mdm_devices:
            return (mdm_devices[search], 'mdm')

        # Partial match
        for key, device in mdm_devices.items():
            if search in key:
                return (device, 'mdm')

    return (None, '')

def find_agent_device(search_term: str, cache: Optional[Dict] = None) -> Optional[Dict]:
    """Find device in Agent/Endpoint Central."""
    device, source = find_device(search_term, cache, source='agent')
    return device

def find_mdm_device(search_term: str, cache: Optional[Dict] = None) -> Optional[Dict]:
    """Find device in MDM."""
    device, source = find_device(search_term, cache, source='mdm')
    return device


def find_mdm_devices_by_email(email: str, cache: Optional[Dict] = None,
                               include_removed: bool = False) -> list:
    """Find all MDM devices associated with an email address.

    Args:
        email: User email address to search for
        cache: Optional pre-loaded cache
        include_removed: Include already-removed devices (default: False)

    Returns:
        List of unique device dictionaries matching the email, sorted by device_name
    """
    if cache is None:
        cache = ensure_cache(silent=True)

    email_lower = email.lower().strip()
    mdm_devices = cache.get('mdm_devices', {})

    # Track unique devices by device_id to avoid duplicates
    seen_device_ids = set()
    matching_devices = []

    for key, device in mdm_devices.items():
        device_id = device.get('device_id')

        # Skip if we've already seen this device
        if device_id in seen_device_ids:
            continue

        # Check user email
        user_info = device.get('user', {})
        user_email = user_info.get('user_email', '').lower()

        if user_email == email_lower:
            # Check if already removed
            is_removed = device.get('is_removed') in [True, 'true', 'True', 'TRUE', 1, '1']

            if is_removed and not include_removed:
                continue

            seen_device_ids.add(device_id)
            matching_devices.append(device)

    # Sort by device name for consistent output
    matching_devices.sort(key=lambda d: d.get('device_name', '').lower())

    return matching_devices


def deprovision_mdm_devices_batch(device_ids: list, token: str, wipe_type: int = 1, wipe_reason: str = "3") -> Dict[str, Any]:
    """Deprovision multiple devices from MDM, chunking to respect API limits.

    API limits per ManageEngine docs:
      wipe_type 1 (corporate wipe): max 25 devices per call
      wipe_type 2 (factory reset):  max 10 devices per call

    Args:
        device_ids: List of MDM device IDs
        token: Valid access token
        wipe_type: 1=Corporate wipe, 2=Factory reset
        wipe_reason: Wipe reason code (default "3", use "2" for supervised/offboarding)

    Returns:
        Dict with 'success' list and 'failed' list (merged across all chunks)
    """
    max_per_call = 10 if wipe_type == 2 else 25
    url = "https://mdm.manageengine.com/api/v1/mdm/devices/actions/deprovision"
    headers = get_headers(token)

    merged = {'success': [], 'failed': []}

    # Split into chunks respecting the API limit
    for i in range(0, len(device_ids), max_per_call):
        chunk = device_ids[i:i + max_per_call]
        payload = {
            "wipe_type": str(wipe_type),
            "wipe_reason": str(wipe_reason),
            "other_reason": "Bulk deprovision via automation",
            "device_ids": [str(did) for did in chunk]
        }

        try:
            response = requests.post(url, headers=headers, json=payload, timeout=60)
            data = response.json()

            success_list = data.get('successlist', [])
            success_str = [str(s) for s in success_list]

            merged['success'].extend([did for did in chunk if str(did) in success_str])
            merged['failed'].extend([did for did in chunk if str(did) not in success_str])
        except Exception as e:
            log_error(f"Batch deprovision failed for chunk {i // max_per_call + 1}: {e}")
            merged['failed'].extend(chunk)

    return merged

# =============================================================================
# API HELPERS
# =============================================================================

def get_installed_software(resource_id: int, config: Optional[Dict] = None,
                           token: Optional[str] = None) -> list:
    """Get installed software for a device."""
    if config is None:
        config = load_config('agent')
    if token is None:
        token = get_access_token(config, 'agent')

    url = f"{config['server_url']}/api/1.4/inventory/installedsoftware"
    headers = get_headers(token)

    all_software = []
    page = 1

    while True:
        try:
            params = {'resid': resource_id, 'page': page}
            response = requests.get(url, headers=headers, params=params, timeout=30)
            response.raise_for_status()

            text = response.text.strip()
            if not text.startswith('{'):
                break

            data = json.loads(text)
            message_response = data.get('message_response', {})
            software_list = message_response.get('installedsoftware', [])

            if not software_list:
                software_list = message_response.get('software', [])

            if not software_list:
                break

            all_software.extend(software_list)

            total = message_response.get('total', 0)
            limit = message_response.get('limit', 100)

            if page * limit >= total:
                break

            page += 1
        except:
            break

    return all_software

def get_startup_items(resource_id: int, config: Optional[Dict] = None,
                      token: Optional[str] = None) -> list:
    """Get startup items for a device (catches LaunchDaemons on Mac)."""
    if config is None:
        config = load_config('agent')
    if token is None:
        token = get_access_token(config, 'agent')

    url = f"{config['server_url']}/api/1.4/inventory/startupinfo"
    headers = get_headers(token)

    try:
        params = {'resid': resource_id}
        response = requests.get(url, headers=headers, params=params, timeout=30)

        text = response.text.strip()
        if text.startswith('{'):
            data = json.loads(text)
            message_response = data.get('message_response', {})
            items = message_response.get('startupinfo', [])
            if not items:
                items = message_response.get('startup', [])
            return items
    except:
        pass

    return []

def trigger_scan(resource_id: int) -> bool:
    """Trigger inventory scan for a device."""
    config = load_config('agent')
    token = get_access_token(config, 'agent')

    url = f"{config['server_url']}/api/1.4/inventory/scan"
    headers = get_headers(token)

    try:
        data = {'resid': resource_id}
        response = requests.post(url, headers=headers, json=data, timeout=30)
        return response.status_code == 200
    except:
        return False

def deprovision_mdm_device(device_id: int, token: str, wipe_type: int = 1, wipe_reason: str = "3") -> bool:
    """Deprovision a device from MDM.

    Args:
        device_id: MDM device ID
        token: Valid access token
        wipe_type: 1=Corporate wipe, 2=Factory reset
        wipe_reason: Wipe reason code (default "3", use "2" for supervised devices)

    Returns:
        True if successful
    """
    url = "https://mdm.manageengine.com/api/v1/mdm/devices/actions/deprovision"
    headers = get_headers(token)

    payload = {
        "wipe_type": str(wipe_type),
        "wipe_reason": str(wipe_reason),
        "other_reason": "Device offboarded via automation",
        "device_ids": [str(device_id)]
    }

    try:
        response = requests.post(url, headers=headers, json=payload, timeout=30)
        data = response.json()

        success_list = data.get('successlist', [])
        success_str = [str(s) for s in success_list]
        return str(device_id) in success_str
    except Exception as e:
        log_error(f"Deprovision failed: {e}")
        return False

# =============================================================================
# MAIN (for testing)
# =============================================================================

if __name__ == "__main__":
    import sys

    if len(sys.argv) > 1 and sys.argv[1] == '--test':
        log_info("Testing me_core.py...")

        # Test cache
        cache = ensure_cache(silent=False)
        log_success(f"Agent devices: {len(cache.get('agent_devices', {}))}")
        log_success(f"MDM devices: {len(cache.get('mdm_devices', {}))}")

        # Test lookup
        if len(sys.argv) > 2:
            device, source = find_device(sys.argv[2], cache)
            if device:
                log_success(f"Found in {source}: {device.get('computer_name') or device.get('device_name')}")
            else:
                log_warn("Device not found")
    else:
        print("Usage: python me_core.py --test [search_term]")
