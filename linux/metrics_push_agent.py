#!/usr/bin/env python3
"""metrics_push_agent.py -- push Prometheus metrics to a perfSONAR archive.

Scrapes a local Prometheus endpoint (node_exporter, with SINDAN's textfile
metrics) and writes the samples straight into the perfSONAR archive's
OpenSearch as `prometheus_<type>` documents, in the same shape perfSONAR's own
pull pipeline produces (logstash http_poller + prometheus_parse.rb):

    {"@timestamp", "@version": "1", "type": "node",
     "meta": {"id": <observation point>, "labels": {...}, "uname": {...}, "os": {...}},
     "values": {<metric>: {"val", "delta", "rate"}}}

One document per label set, metrics with the same labels merged into it;
node_uname_info / node_os_info become meta.uname / meta.os of every document;
go_* and node_scrape_* are skipped; delta/rate are against the previous
sample of the same series (none on the first). So dashboards and queries made
for pulled hosts work unchanged on pushed ones.

This is for observation points the archive cannot reach (NAT, firewalls): the
agent only makes outbound HTTPS requests. Unlike pulling, @timestamp is the
scrape time at the sensor, and batches that cannot be delivered are spooled
to disk and re-sent in order, so an outage leaves no gap.

Two deliberate differences from prometheus_parse.rb:
  - label values are parsed per the exposition format (commas inside quotes,
    escaped \\ \" \\n are handled); the Ruby parser splits on every comma and
    keeps escapes verbatim, which mangles e.g. SSIDs containing commas.
  - non-finite values (NaN, +Inf) are dropped: JSON cannot carry them.

Configuration (environment, or the matching --option):
  PUSH_SCRAPE_URL   http://localhost:9100/metrics, or file:///<dir> for the
                    *.prom files of a node_exporter textfile directory
  PUSH_SCRAPE_INSECURE yes = skip TLS verification of the scrape URL (e.g.
                    https://localhost/perfsonar_host_exporter, self-signed)
  PUSH_META_ID      stable id of the observation point (required; perfSONAR
                    uses the address the archive polls)
  PUSH_OS_URL       e.g. https://172.27.160.35/opensearch (required)
  PUSH_OS_AUTH      user:password (or PUSH_OS_AUTH_FILE with that one line)
  PUSH_OS_INSECURE  yes = skip TLS verification (self-signed archive)
  PUSH_TYPE         node            -> index prometheus_node
  PUSH_INTERVAL     60              seconds between scrapes
  PUSH_SPOOL_DIR    /var/lib/metrics-push-agent/spool
  PUSH_SPOOL_MAX    1440            batches kept (oldest dropped first)
  PUSH_INDEX        index to write (default prometheus_<type>)

Document mode (PUSH_DOC_DIR, instead of scraping): every *.json file in the
directory is one document, sent as it is plus meta.id, in file-name order;
the name of the last file accepted is kept in the spool directory, so the
agent needs only read access to the directory and its writer removes old
files (SINDAN's ST_RAW_DIR, raw speedtest documents).
  PUSH_DOC_DIR      directory of the documents
  PUSH_DOC_BATCH    20              documents per bulk request

  --once      one scrape + send, then exit
  --dry-run   print the ndjson bulk body instead of sending (implies --once)

Standard library only (python3 >= 3.8).
"""
import argparse
import base64
import datetime
import json
import math
import os
import re
import ssl
import sys
import time
import urllib.error
import urllib.request

META_METRICS = {"node_uname_info": "uname", "node_os_info": "os"}
SKIP = re.compile(r"^(node_scrape_|go_)")
# metric name, optional {labels}, value, optional timestamp
LINE = re.compile(r"^([a-zA-Z_:][a-zA-Z0-9_:]*)(\{.*\})?\s+(\S+)(?:\s+-?\d+)?\s*$")
LABEL = re.compile(r'\s*([a-zA-Z_][a-zA-Z0-9_]*)\s*=\s*"((?:[^"\\]|\\.)*)"\s*,?')
UNESC = re.compile(r"\\(.)")


def log(msg):
    print(f"metrics_push_agent: {msg}", file=sys.stderr, flush=True)


def parse_labels(s):
    labels = {}
    if not s:
        return labels
    body, pos = s[1:-1], 0
    while pos < len(body):
        m = LABEL.match(body, pos)
        if not m:
            raise ValueError(f"bad labels: {s[:80]}")
        labels[m.group(1)] = UNESC.sub(
            lambda e: "\n" if e.group(1) == "n" else e.group(1), m.group(2))
        pos = m.end()
    return labels


def parse_exposition(text):
    """-> list of (name, labels dict, float value)"""
    out = []
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        m = LINE.match(line)
        if not m:
            continue
        name = m.group(1)
        if SKIP.match(name):
            continue
        try:
            val = float(m.group(3))
            labels = parse_labels(m.group(2))
        except ValueError:
            continue
        if math.isfinite(val):
            out.append((name, labels, val))
    return out


class Formatter:
    """Samples -> perfSONAR prometheus_<type> documents, keeping rate state."""

    def __init__(self, meta_id, rtype):
        self.meta_id, self.rtype, self.prev = meta_id, rtype, {}

    def documents(self, samples, now):
        ts = int(now)
        meta_extra, records = {}, {}
        for name, labels, val in samples:
            key = tuple(sorted(labels.items()))
            v = {"val": val}
            p = self.prev.get((name, key))
            if p is not None:
                v["delta"] = val - p[1]
                if ts > p[0]:
                    v["rate"] = v["delta"] / (ts - p[0])
            self.prev[(name, key)] = (ts, val)
            if name in META_METRICS:
                meta_extra[META_METRICS[name]] = labels
                continue
            rec = records.setdefault(key, {"labels": labels, "values": {}})
            rec["values"][name] = v
        stamp = datetime.datetime.fromtimestamp(now, datetime.timezone.utc) \
            .strftime("%Y-%m-%dT%H:%M:%S.%fZ")
        docs = []
        for rec in records.values():
            meta = {"id": self.meta_id, "labels": rec["labels"]}
            meta.update(meta_extra)
            docs.append({"@timestamp": stamp, "@version": "1", "type": self.rtype,
                         "meta": meta, "values": rec["values"]})
        return docs


def bulk_body(index, docs):
    head = json.dumps({"create": {"_index": index}})
    return "".join(f"{head}\n{json.dumps(d, ensure_ascii=False)}\n" for d in docs)


class Sender:
    def __init__(self, url, auth, insecure, timeout=30):
        self.url = url.rstrip("/") + "/_bulk"
        self.headers = {"Content-Type": "application/x-ndjson"}
        if auth:
            self.headers["Authorization"] = "Basic " + base64.b64encode(auth.encode()).decode()
        self.ctx = ssl.create_default_context()
        if insecure:
            self.ctx.check_hostname = False
            self.ctx.verify_mode = ssl.CERT_NONE
        self.timeout = timeout

    def send(self, body):
        """True if every document was accepted. Raises on transport errors."""
        req = urllib.request.Request(self.url, data=body.encode(), headers=self.headers,
                                     method="POST")
        with urllib.request.urlopen(req, timeout=self.timeout, context=self.ctx) as r:
            res = json.load(r)
        if not res.get("errors"):
            return True
        errs = [i["create"] for i in res.get("items", []) if i.get("create", {}).get("error")]
        log(f"bulk: {len(errs)} of {len(res.get('items', []))} rejected, first: "
            f"{json.dumps(errs[0]['error'])[:300] if errs else '?'}")
        # Refusals that are not about the documents (permissions, a missing
        # data stream, overload) would refuse anything: retry those.
        if any(e.get("status", 0) in (401, 403, 404, 429) or e.get("status", 0) >= 500
               or "security" in str(e.get("error", {}).get("type", "")) for e in errs):
            raise ValueError("bulk refused by the archive, not by the documents")
        # A document the archive refuses (mapping conflict, ...) will be refused
        # again; drop the batch rather than block the spool. Auth/permission
        # problems come back as HTTP errors, not here, and are retried.
        return False


class Spool:
    def __init__(self, path, keep):
        self.path, self.keep = path, keep
        os.makedirs(path, exist_ok=True)

    def files(self):
        return sorted(f for f in os.listdir(self.path) if f.endswith(".ndjson"))

    def put(self, body, now):
        name = os.path.join(self.path, f"{now:.6f}.ndjson")
        with open(name + ".tmp", "w", encoding="utf-8") as f:
            f.write(body)
        os.replace(name + ".tmp", name)
        files = self.files()
        for old in files[:max(0, len(files) - self.keep)]:
            os.unlink(os.path.join(self.path, old))
            log(f"spool full, dropped {old}")

    def flush(self, sender):
        """Send spooled batches oldest first; stop at the first transport failure."""
        for f in self.files():
            p = os.path.join(self.path, f)
            with open(p, encoding="utf-8") as fh:
                body = fh.read()
            sender.send(body)          # raises -> keep this and later batches
            os.unlink(p)


def scrape(url, timeout=20, insecure=False):
    """HTTP(S) endpoint, a file, or a node_exporter textfile directory
    (file:///dir: all *.prom files in it, like the textfile collector)."""
    if url.startswith("file://"):
        path = urllib.request.url2pathname(url[len("file://"):])
        if os.path.isdir(path):
            parts = []
            for name in sorted(os.listdir(path)):
                if name.endswith(".prom") and not name.startswith("."):
                    with open(os.path.join(path, name), encoding="utf-8", errors="replace") as f:
                        parts.append(f.read())
            return "\n".join(parts)
    ctx = None
    if insecure and url.startswith("https:"):
        ctx = ssl.create_default_context()
        ctx.check_hostname = False
        ctx.verify_mode = ssl.CERT_NONE
    with urllib.request.urlopen(url, timeout=timeout, context=ctx) as r:
        return r.read().decode("utf-8", "replace")


class DocDir:
    """*.json files of a directory, each one document, sent once in name order."""

    def __init__(self, path, state_dir, meta_id, batch):
        self.path, self.meta_id, self.batch = path, meta_id, batch
        os.makedirs(state_dir, exist_ok=True)
        self.state = os.path.join(state_dir, "last-sent")

    def last(self):
        try:
            with open(self.state, encoding="utf-8") as f:
                return f.readline().strip()
        except OSError:
            return ""

    def mark(self, name):
        with open(self.state + ".tmp", "w", encoding="utf-8") as f:
            f.write(name + "\n")
        os.replace(self.state + ".tmp", self.state)

    def pending(self):
        last = self.last()
        try:
            names = os.listdir(self.path)
        except OSError:
            return []
        return sorted(n for n in names
                      if n.endswith(".json") and not n.startswith(".") and n > last)

    def documents(self, names):
        docs = []
        for n in names:
            try:
                with open(os.path.join(self.path, n), encoding="utf-8") as f:
                    d = json.load(f)
            except (OSError, ValueError) as e:
                log(f"skipping {n}: {e}")
                continue
            if not isinstance(d, dict) or "@timestamp" not in d:
                log(f"skipping {n}: not a document with @timestamp")
                continue
            meta = d.setdefault("meta", {})
            if isinstance(meta, dict):
                meta.setdefault("id", self.meta_id)
            docs.append(d)
        return docs

    def flush(self, sender, index, dry_run=False):
        """Send pending files in batches; stop at the first transport failure."""
        names = self.pending()
        for i in range(0, len(names), self.batch):
            chunk = names[i:i + self.batch]
            docs = self.documents(chunk)
            if docs:
                body = bulk_body(index, docs)
                if dry_run:
                    sys.stdout.write(body)
                    return
                sender.send(body)   # raises -> these files are sent next time
            self.mark(chunk[-1])


def env(name, default=None):
    v = os.environ.get(name)
    return v if v not in (None, "") else default


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--scrape-url", default=env("PUSH_SCRAPE_URL", "http://localhost:9100/metrics"))
    ap.add_argument("--scrape-insecure", action="store_true",
                    default=env("PUSH_SCRAPE_INSECURE") == "yes")
    ap.add_argument("--meta-id", default=env("PUSH_META_ID"))
    ap.add_argument("--os-url", default=env("PUSH_OS_URL"))
    ap.add_argument("--auth-file", default=env("PUSH_OS_AUTH_FILE"))
    ap.add_argument("--insecure", action="store_true", default=env("PUSH_OS_INSECURE") == "yes")
    ap.add_argument("--type", default=env("PUSH_TYPE", "node"))
    ap.add_argument("--interval", type=float, default=float(env("PUSH_INTERVAL", "60")))
    ap.add_argument("--spool-dir", default=env("PUSH_SPOOL_DIR", "/var/lib/metrics-push-agent/spool"))
    ap.add_argument("--spool-max", type=int, default=int(env("PUSH_SPOOL_MAX", "1440")))
    ap.add_argument("--index", default=env("PUSH_INDEX"))
    ap.add_argument("--doc-dir", default=env("PUSH_DOC_DIR"))
    ap.add_argument("--doc-batch", type=int, default=int(env("PUSH_DOC_BATCH", "20")))
    ap.add_argument("--once", action="store_true")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args(argv)

    if not a.meta_id:
        ap.error("PUSH_META_ID / --meta-id is required")
    if not a.dry_run and not a.os_url:
        ap.error("PUSH_OS_URL / --os-url is required")
    auth = env("PUSH_OS_AUTH")
    if a.auth_file:
        with open(a.auth_file, encoding="utf-8") as f:
            auth = f.readline().strip()

    index = a.index or f"prometheus_{a.type}"
    sender = None if a.dry_run else Sender(a.os_url, auth, a.insecure)

    if a.doc_dir:
        docdir = DocDir(a.doc_dir, a.spool_dir, a.meta_id, max(1, a.doc_batch))
        while True:
            start = time.time()
            try:
                docdir.flush(sender, index, a.dry_run)
            except (OSError, urllib.error.URLError, ValueError) as e:
                log(f"send failed ({e}); {len(docdir.pending())} documents wait")
            if a.once or a.dry_run:
                return 0
            time.sleep(max(1.0, a.interval - (time.time() - start)))

    fmt = Formatter(a.meta_id, a.type)
    spool = None if a.dry_run else Spool(a.spool_dir, a.spool_max)

    while True:
        start = time.time()
        try:
            docs = fmt.documents(parse_exposition(scrape(a.scrape_url, insecure=a.scrape_insecure)), start)
        except (OSError, urllib.error.URLError) as e:
            log(f"scrape {a.scrape_url} failed: {e}")
            docs = []
        if docs:
            body = bulk_body(index, docs)
            if a.dry_run:
                sys.stdout.write(body)
                return 0
            try:
                spool.flush(sender)
                sender.send(body)
            except (OSError, urllib.error.URLError, ValueError) as e:
                log(f"send failed ({e}); spooled {len(docs)} documents")
                spool.put(body, start)
        if a.once or a.dry_run:
            return 0
        time.sleep(max(1.0, a.interval - (time.time() - start)))


if __name__ == "__main__":
    sys.exit(main())
