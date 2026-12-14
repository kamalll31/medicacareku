"""Mengisi prices.json dari AWS Price List API (harga daftar resmi) -- tanpa mengetik angka dari ingatan.

  python experiments/fetch_prices.py                 # tampilkan hasil + kandidat (tidak menulis)
  python experiments/fetch_prices.py --write         # tulis ke experiments/prices.json (+ captured_at dan jejak asal)

Butuh AWS CLI dengan izin pricing:GetProducts (API gratis; endpoint di us-east-1, otomatis). Untuk tiap tarif dipilih
usagetype yang cocok TEPAT satu; bila nol atau lebih dari satu, tarif dibiarkan kosong dan kandidatnya dicetak supaya kamu
memilih sendiri. Tier berjenjang: dipakai tier pertama yang harganya > 0 (dicatat di `_provenance`).
`always_on_reference.monthly_usd` tidak diisi di sini: itu pilihanmu (AWS Pricing Calculator).
SELALU cocokkan 2-3 angka dengan AWS Pricing Calculator sebelum dipakai, dan baca kolom `description`/`unit` pada keluaran.
"""
import argparse
import json
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
LOCATION = "Asia Pacific (Sydney)"   # ap-southeast-2

# (jalur di prices.json, service code, regex usagetype [fullmatch], pengali -> satuan di prices.json, kata kunci kandidat)
RULES = [
    (("lambda", "per_million_requests"), "AWSLambda", r"[A-Z0-9]+-Request", 1e6, "request"),
    (("lambda", "per_gb_second", "x86_64"), "AWSLambda", r"[A-Z0-9]+-Lambda-GB-Second", 1, "gb-second"),
    (("lambda", "per_gb_second", "arm64"), "AWSLambda", r"[A-Z0-9]+-Lambda-GB-Second-ARM", 1, "gb-second"),
    (("apigw_http", "per_million_requests"), "AmazonApiGateway", r"[A-Z0-9]+-ApiGatewayHttpRequest", 1e6, "http"),
    (("apigw_websocket", "per_million_messages"), "AmazonApiGateway", r"[A-Z0-9]+-ApiGatewayMessage", 1e6, "message"),
    (("apigw_websocket", "per_million_connection_minutes"), "AmazonApiGateway", r"[A-Z0-9]+-ApiGatewayMinute", 1e6, "minute"),
    (("dynamodb_on_demand", "per_million_rru"), "AmazonDynamoDB", r"[A-Z0-9]+-ReadRequestUnits", 1e6, "requestunits"),
    (("dynamodb_on_demand", "per_million_wru"), "AmazonDynamoDB", r"[A-Z0-9]+-WriteRequestUnits", 1e6, "requestunits"),
    (("cloudwatch_logs", "per_gb_ingested"), "AmazonCloudWatch", r"[A-Z0-9]+-DataProcessing-Bytes", 1, "dataprocessing"),
]


def aws_products(aws_exe, service_code, location):
    flt = json.dumps([{"Type": "TERM_MATCH", "Field": "location", "Value": location}])
    r = subprocess.run([aws_exe, "pricing", "get-products", "--service-code", service_code, "--region", "us-east-1",
                        "--filters", flt, "--output", "json"], capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(f"aws pricing get-products ({service_code}) gagal: {r.stderr.strip()[:300]}")
    return [json.loads(x) for x in json.loads(r.stdout).get("PriceList", [])]


def first_tier_price(product):
    """(harga USD per unit, unit, deskripsi, beginRange) tier pertama yang harganya > 0; None bila tak ada harga."""
    best = None
    for term in (product.get("terms", {}).get("OnDemand") or {}).values():
        dims = sorted(term["priceDimensions"].values(), key=lambda d: float(d.get("beginRange") or 0))
        for d in dims:
            price = float(d["pricePerUnit"].get("USD", 0))
            if price > 0:
                cand = (price, d.get("unit"), d.get("description"), d.get("beginRange"))
                if best is None or float(cand[3] or 0) < float(best[3] or 0):
                    best = cand
                break
    return best


def resolve(products_by_service, rules=RULES):
    """-> (nilai {path: harga}, jejak {path: info}, belum_terpecahkan [(path, kandidat)])."""
    values, prov, unresolved = {}, {}, []
    for path, service, pattern, mult, keyword in rules:
        prods = products_by_service.get(service, [])
        rx = re.compile(pattern)
        hits = [p for p in prods if rx.fullmatch(p.get("product", {}).get("attributes", {}).get("usagetype", ""))]
        priced = [(p, first_tier_price(p)) for p in hits]
        priced = [(p, t) for p, t in priced if t]
        # beberapa SKU bisa berusagetype sama (mis. atribut berbeda): harga unik dianggap satu
        distinct = {t[0] for _, t in priced}
        if len(distinct) == 1:
            p, t = priced[0]
            values[path] = t[0] * mult
            prov[".".join(path)] = {"usagetype": p["product"]["attributes"]["usagetype"], "unit": t[1], "description": t[2],
                                     "tier_begin": t[3], "usd_per_unit": t[0], "multiplier": mult}
        else:
            cands = sorted({p.get("product", {}).get("attributes", {}).get("usagetype", "") for p in prods
                            if keyword in p.get("product", {}).get("attributes", {}).get("usagetype", "").lower()})
            unresolved.append((path, cands[:15]))
    return values, prov, unresolved


def apply(prices, values, prov):
    for path, v in values.items():
        node = prices
        for k in path[:-1]:
            node = node.setdefault(k, {})
        node[path[-1]] = round(v, 10)
    prices["captured_at"] = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    prices["location"] = LOCATION
    prices["_provenance"] = prov
    return prices


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--aws", default="aws")
    ap.add_argument("--location", default=LOCATION)
    ap.add_argument("--prices", default=str(HERE / "prices.json"))
    ap.add_argument("--write", action="store_true")
    a = ap.parse_args()
    services = sorted({r[1] for r in RULES})
    try:
        data = {s: aws_products(a.aws, s, a.location) for s in services}
    except (RuntimeError, OSError) as e:
        sys.exit(str(e))
    values, prov, unresolved = resolve(data)
    print(f"Lokasi: {a.location}. Produk diambil: " + ", ".join(f"{s}={len(v)}" for s, v in data.items()))
    for path, v in values.items():
        i = prov[".".join(path)]
        print(f"  {'.'.join(path):<52} {v:>14.10g}   [{i['usagetype']}; {i['unit']}; tier mulai {i['tier_begin']}]\n"
              f"      {i['description']}")
    for path, cands in unresolved:
        print(f"  BELUM TERPECAHKAN: {'.'.join(path)}  kandidat usagetype: {cands or '(tidak ada)'}")
    if a.write:
        prices = json.loads(Path(a.prices).read_text())
        Path(a.prices).write_text(json.dumps(apply(prices, values, prov), indent=2))
        print(f"\nDitulis ke {a.prices}. Isi manual: always_on_reference.monthly_usd"
              + (" dan tarif yang belum terpecahkan di atas." if unresolved else "."))
    else:
        print("\n(Tidak menulis. Tambahkan --write setelah hasilnya kamu periksa.)")
    sys.exit(2 if unresolved else 0)


if __name__ == "__main__":
    main()
