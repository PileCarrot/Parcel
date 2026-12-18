"""Interactive local AI smoke test; API key remains in process memory."""
import datetime
import getpass
import json
import os
import sys
import ssl
import urllib.error
from http.server import ThreadingHTTPServer
from server import Handler, parse

def main():
    if not sys.stdin.isatty():
        raise SystemExit("Run this script in an interactive private Terminal.")
    key = getpass.getpass("Paste your DeepSeek API key (hidden), then press Enter: ").strip()
    if not key.startswith("sk-") or len(key) < 20 or any(c.isspace() for c in key):
        raise SystemExit("Invalid key format. No request sent.")
    os.environ["DEEPSEEK_API_KEY"] = key
    try:
        result = parse({"text": "明天要提交测试报告，预计50分钟",
                        "now": datetime.datetime.now().astimezone().isoformat(timespec="seconds"), "focusMinutes": 25})
        tasks = result.get("tasks", [])
        if not any(isinstance(t, dict) and t.get("estimateMinutes") == 50 for t in tasks):
            raise RuntimeError("Unexpected parsed estimate")
    except urllib.error.HTTPError as error:
        raise SystemExit(f"DeepSeek returned HTTP {error.code}; check key, balance and model.")
    except urllib.error.URLError as error:
        if isinstance(error.reason, ssl.SSLCertVerificationError):
            raise SystemExit("HTTPS certificate verification failed. Check the Python CA installation.")
        raise SystemExit(f"Cannot reach DeepSeek ({type(error.reason).__name__}). Check internet connection.")
    except Exception as error:
        raise SystemExit(f"AI test failed ({type(error).__name__}). No key printed.")
    print("DeepSeek test passed. Parsed sample:")
    print(json.dumps(result, ensure_ascii=False, indent=2))
    print("Parcel gateway running at http://127.0.0.1:8765. Keep this window open.")
    try:
        ThreadingHTTPServer(("127.0.0.1", 8765), Handler).serve_forever()
    except KeyboardInterrupt:
        print("\nGateway stopped.")

if __name__ == "__main__":
    main()
