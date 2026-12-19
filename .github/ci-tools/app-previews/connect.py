"""App Store Connect transport for version-localized APP_PREVIEW placements."""
import base64
import http.client
import json
import os
import re
import subprocess
import time
from urllib.parse import urlencode, urlsplit

from bundle import DEVICES, one, require

HOST = "api.appstoreconnect.apple.com"
VIDEO = "appAssetLibraryVideos"
PLACEMENT = "appAssetLibraryPlacements"
CATEGORY = "APP_SCREENSHOTS_AND_PREVIEWS"
FIELDS = "fileName,fileSize,previewFrameTimeCode,previewFrameImage,state,specId,stateDetails,category"


def identifier(value):
    require(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._-]*", value) and ".." not in value,
            "Unsafe Apple identifier")
    return value


def relationship(kind, value):
    return {"data": {"type": kind, "id": identifier(value)}}


def token():
    def encode(data):
        return base64.urlsafe_b64encode(data).decode().rstrip("=")

    now = int(time.time())
    header = {"alg": "ES256", "kid": os.environ["ASC_KEY_ID"], "typ": "JWT"}
    claims = {"iss": os.environ["ASC_ISSUER_ID"], "aud": "appstoreconnect-v1",
              "iat": now - 5, "exp": now + 600}
    body = ".".join(encode(json.dumps(v).encode()) for v in (header, claims))
    result = subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-sign",
                             os.environ["ASC_PRIVATE_KEY_PATH"]], input=body.encode(),
                            capture_output=True, env={"PATH": "/usr/bin:/bin"})
    require(result.returncode == 0, "Unable to sign App Store Connect request")
    # Convert OpenSSL's DER pair of positive ES256 integers to the JWT's raw R || S.
    der = result.stdout
    offset = 4 + der[3]
    require(der[0] == 48 and der[2] == der[offset] == 2, "Invalid signing result")
    pair = (der[4:offset], der[offset + 2:])
    return body + "." + encode(b"".join(int.from_bytes(n, "big").to_bytes(32, "big") for n in pair))


def upload(raw, operations):
    # Preflight every part before sending any bytes. Never forward API credentials.
    offset = 0
    parts = []
    require(all(type(p.get("offset")) is int and type(p.get("length")) is int
                for p in operations), "Missing or invalid byte range")
    for op in sorted(operations, key=lambda part: part["offset"]):
        u = urlsplit(op["url"])
        require(u.scheme == "https" and u.hostname and u.port in (None, 443) and
                not u.username and not u.password and not u.fragment and
                u.hostname.endswith((".apple.com", ".icloud.com", ".mzstatic.com")),
                "Unexpected upload host")
        headers = {h["name"]: h["value"] for h in op["requestHeaders"]}
        require(len({k.lower() for k in headers}) == len(op["requestHeaders"]),
                "Duplicate upload header")
        require(not {"authorization", "cookie", "proxy-authorization", "host"}.intersection(
            name.lower() for name in headers), "Unexpected upload headers")
        require(op["method"] == "PUT" and op["offset"] == offset and op["length"] > 0,
                "Invalid part or overlap")
        end = offset + op["length"]
        parts.append((u.hostname, u.path + ("?" + u.query if u.query else ""), headers, offset, end))
        offset = end
    require(offset == len(raw) and parts, "Incomplete upload byte ranges")
    for host, path, headers, start, end in parts:
        conn = http.client.HTTPSConnection(host, timeout=180)
        try:
            conn.request("PUT", path, raw[start:end], headers)
            response = conn.getresponse()
            response.read()
            require(200 <= response.status < 300, f"Part upload HTTP {response.status}")
        except (OSError, http.client.HTTPException):
            raise RuntimeError("Part upload interrupted. Check the reservation before resuming.") from None
        finally:
            conn.close()


def video(row, strict=True):
    a = row["attributes"]
    frame = a.get("previewFrameImage") or {}
    state = frame.get("state") or {}
    image = frame.get("image") or a.get("previewImage") or {}
    delivery = a.get("assetDeliveryState") or {}
    issues = bool(a.get("stateDetails")) or any(
        d.get(k) for d in (state, delivery) for k in ("warnings", "errors"))
    require(not (strict and issues), "Video or poster has Apple processing issues")
    return dict(id=identifier(row["id"]), name=a.get("fileName"), bytes=a.get("fileSize"), issues=issues,
                spec=a.get("specId"), category=a.get("category"), poster=a.get("previewFrameTimeCode"),
                state=a.get("state"), delivered=delivery.get("state"), frame=state.get("state"),
                image=bool(image.get("templateUrl")), size=[image.get("width"), image.get("height")])


class Connect:
    def __init__(self):
        self.interval = 1.25
        self.next_request = 0

    def request(self, method, path, data=None):
        require(path.startswith("/v1/") and ".." not in path, "Unsafe API path")
        time.sleep(max(0, self.next_request - time.monotonic()))
        self.next_request = time.monotonic() + self.interval
        headers = {"Authorization": "Bearer " + token(), "Content-Type": "application/json"}
        body = json.dumps({"data": data}).encode() if data is not None else None
        conn = http.client.HTTPSConnection(HOST, timeout=60)
        try:
            conn.request(method, path, body, headers)
            r = conn.getresponse()
            raw = r.read()
            limit = re.search(r"user-hour-lim:(\d+)", r.getheader("X-Rate-Limit", ""))
            if limit and int(limit[1]):
                self.interval = 3600 / (.8 * int(limit[1]))
            if not 200 <= r.status < 300:
                delay = r.getheader("Retry-After", "")
                cooldown = f" Retry-After {delay}." if delay else ""
                raise RuntimeError(f"{method} {path.split('/')[2]} HTTP {r.status}.{cooldown}")
            return json.loads(raw) if raw else {}
        finally:
            conn.close()

    def get(self, path, **query):
        return self.request("GET", "/v1/" + path + ("?" + urlencode(query) if query else ""))

    def pages(self, path, **query):
        page = self.get(path, limit=200, **query)
        seen = set()
        while True:
            yield page
            link = (page.get("links") or {}).get("next")
            if not link:
                return
            u = urlsplit(link)
            require(link not in seen and u.scheme == "https" and u.netloc == HOST
                    and u.path == "/v1/" + path, "Invalid pagination")
            seen.add(link)
            page = self.request("GET", u.path + "?" + u.query)

    def rows(self, path, **query):
        return [row for page in self.pages(path, **query) for row in page["data"]]

    def guard(self, target):
        row = self.get("appStoreVersions/" + identifier(target["versionId"]))["data"]
        a = row["attributes"]
        require(row["id"] == target["versionId"] and a["versionString"] == target["version"]
                and a["platform"] == "IOS" and a["appVersionState"] == a["appStoreState"]
                == "PREPARE_FOR_SUBMISSION", "Target is not the editable iOS draft")

    def target(self, doc, groups):
        app = one(self.rows("apps", **{"filter[bundleId]": doc["bundleId"]}))
        require(app["attributes"]["bundleId"] == doc["bundleId"], "Unexpected bundle")
        path = "apps/" + identifier(app["id"])
        version = one(x for x in self.rows(path + "/appStoreVersions", **{"filter[platform]": "IOS"})
                      if x["attributes"]["versionString"] == doc["version"])
        target = dict(app=app["id"], version=doc["version"], versionId=identifier(version["id"]),
                      library=identifier(self.get(path + "/assetLibrary")["data"]["id"]))
        self.guard(target)
        localizations = self.rows("appStoreVersions/" + target["versionId"] + "/appStoreVersionLocalizations")
        target["locales"] = {
            code: identifier(one(x for x in localizations if x["attributes"]["locale"] == code)["id"])
            for code in {key.split("/")[0] for key in groups}
        }
        # This unpaginated reference endpoint accepts no limit parameter.
        catalog = one(self.get("appAssetLibraryRefData")["data"])["attributes"]
        preview = one(t for t in catalog["placementTypes"] if t["placementTypeId"] == "APP_PREVIEW")
        require(CATEGORY in preview["acceptsAssetCategories"], "Preview category unavailable")
        target["specs"] = {}
        for key, movies in groups.items():
            device = key.split("/")[1]
            profile, _, w, h = DEVICES[device]
            mapping = one(m for m in preview["specMappings"] if m["placementGroupId"] == profile)
            spec = one(s for s in catalog["videoSpecs"] if s["specId"] in mapping["specs"]
                       and s["dimensions"] == dict(minWidth=w, maxWidth=w, minHeight=h, maxHeight=h))
            require(all(m["bytes"] <= spec["maxFileSize"] for m in movies), "Preview too large")
            target["specs"][device] = spec["specId"]
        return target

    def library(self, target):
        path = "appAssetLibraries/" + identifier(target["library"]) + "/videos"
        return {row["id"]: video(row, strict=False)
                for row in self.rows(path, **{f"fields[{VIDEO}]": FIELDS})}

    def group(self, locale_id, device):
        profile, legacy_type, _, _ = DEVICES[device]
        path = "appStoreVersionLocalizations/" + identifier(locale_id)
        query = {"filter[placementType]": "APP_PREVIEW", "filter[placementGroup]": profile,
                 "sort": "placementGroupPosition", "include": "video", f"fields[{VIDEO}]": FIELDS}
        result = []
        for page in self.pages(path + "/placements", **query):
            included = {v["id"]: v for v in page.get("included", []) if v["type"] == VIDEO}
            for row in page["data"]:
                a = row["attributes"]
                require(row["type"] == PLACEMENT and a["placementGroup"] == profile and
                        a["placementType"] == "APP_PREVIEW" and a["state"] == "ACTIVE",
                        "Unexpected or inactive placement")
                ref = row["relationships"]["video"]["data"]
                require(ref["type"] == VIDEO, "Unexpected media")
                result.append(dict(id=identifier(row["id"]), video=video(included[ref["id"]])))
        legacy = []
        for page in self.pages(path + "/appPreviewSets", include="appPreviews"):
            included = {v["id"]: v for v in page.get("included", []) if v["type"] == "appPreviews"}
            for row in page["data"]:
                if row["attributes"]["previewType"] == legacy_type:
                    refs = row["relationships"]["appPreviews"]["data"]
                    legacy.extend(video(included[r["id"]]) for r in refs)
        keys = ("name", "bytes", "poster", "frame", "size", "image")
        require(len(legacy) == len(result) and all(
            l["delivered"] == "COMPLETE" and l["frame"] == "COMPLETE" and l["image"]
            and all(l[k] == p["video"][k] for k in keys) for l, p in zip(legacy, result)),
            "Waiting for matching ordered preview delivery and posters")
        return result

    def reserve(self, target, movie, name):
        body = dict(type=VIDEO, attributes=dict(fileName=name, fileSize=movie["bytes"],
                    category=CATEGORY, previewFrameTimeCode=movie["poster"]),
                    relationships=dict(assetLibrary=relationship("appAssetLibraries", target["library"])))
        row = self.request("POST", "/v1/" + VIDEO, body)["data"]
        a = row["attributes"]
        require(row["type"] == VIDEO and a["state"] == "AWAITING_UPLOAD" and a["fileName"] == name
                and a["fileSize"] == movie["bytes"] and a["category"] == CATEGORY, "Bad reservation")
        return identifier(row["id"]), a["uploadOperations"]

    def commit(self, vid):
        body = dict(type=VIDEO, id=identifier(vid), attributes=dict(uploaded=True))
        row = self.request("PATCH", "/v1/" + VIDEO + "/" + vid, body)["data"]
        require(row["type"] == VIDEO and row["id"] == vid and row["attributes"]["state"] in
                ("UPLOAD_COMPLETE", "PREPARE_FOR_SUBMISSION"), "Unconfirmed commit")

    def place(self, locale_id, device, vid):
        body = dict(type=PLACEMENT, attributes=dict(placementType="APP_PREVIEW",
                    placementGroup=DEVICES[device][0]), relationships=dict(
                    video=relationship(VIDEO, vid),
                    appStoreVersionLocalization=relationship("appStoreVersionLocalizations", locale_id)))
        row = self.request("POST", "/v1/" + PLACEMENT, body)["data"]
        require(row["type"] == PLACEMENT and row["attributes"]["placementGroup"] == DEVICES[device][0]
                and row["attributes"]["placementType"] == "APP_PREVIEW", "Unexpected placement")
        return identifier(row["id"])

    def detach(self, pid):
        self.request("DELETE", "/v1/" + PLACEMENT + "/" + identifier(pid))

    def order(self, locale_id, device, items):
        kind = "appAssetLibraryPlacementOrderingRequests"
        refs = [relationship(PLACEMENT, p["id"])["data"] for p in items]
        self.request("POST", "/v1/" + kind, dict(
            type=kind, attributes={"placementGroup": DEVICES[device][0]},
            relationships=dict(orderedPlacements={"data": refs},
                               appStoreVersionLocalization=relationship("appStoreVersionLocalizations", locale_id))))
