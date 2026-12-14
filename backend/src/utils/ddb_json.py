"""Deserializer format DynamoDB JSON (event stream) -> dict Python, hanya pustaka standar."""
import re
from decimal import Decimal

_INT = re.compile(r"^-?\d+$")


def from_av(av):
    (t, v), = av.items()
    if t == "S":
        return v
    if t == "N":
        return int(v) if _INT.match(v) else float(Decimal(v))
    if t == "BOOL":
        return v
    if t == "NULL":
        return None
    if t == "L":
        return [from_av(x) for x in v]
    if t == "M":
        return {k: from_av(x) for k, x in v.items()}
    if t == "SS":
        return set(v)
    if t == "NS":
        return {int(x) if _INT.match(x) else float(Decimal(x)) for x in v}
    return v  # B/BS: tidak dipakai


def from_image(image):
    if not image:
        return None
    return {k: from_av(v) for k, v in image.items()}
