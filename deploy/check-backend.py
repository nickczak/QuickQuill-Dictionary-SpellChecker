"""Check a local QuickQuill deployment, including the native engine."""
import json
import sys
from urllib.error import HTTPError
from urllib.request import urlopen


def lookup(base, word):
    try:
        with urlopen(f"{base}/api/word/{word}", timeout=8) as response:
            return json.load(response)
    except HTTPError as error:
        if error.code != 404:
            raise
        return json.load(error)


def check(base):
    # The liveness endpoint alone succeeds even with an empty dictionary.
    if lookup(base, "test").get("lemma") != "test":
        raise ValueError("Missing dictionary entry for test")
    result = lookup(base, "VPS")
    if result.get("lemma") != "vps" and not (
        result.get("found") is False and result.get("query", "").lower() == "vps"
    ):
        raise ValueError("VPS lookup returned a different word")


if __name__ == "__main__":
    try:
        check(sys.argv[1].rstrip("/"))
    except (OSError, ValueError) as error:
        sys.exit(str(error))
