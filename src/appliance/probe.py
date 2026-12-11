import urllib.error
import urllib.request

from appliance.paths import PROBE_URL

REVISION_HEADER = "X-Appliance-Config-Revision"
_opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def probe_revision(timeout_s: float = 1.0, url: str = PROBE_URL) -> str | None:
    try:
        with _opener.open(url, timeout=timeout_s) as response:
            if response.status != 200:
                return None
            return response.headers.get(REVISION_HEADER) or None
    except (urllib.error.URLError, OSError, ValueError):
        return None
