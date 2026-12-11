"""Read-only TestFlight status. Never log credentials, headers or response bodies."""
import json
from pathlib import Path
import subprocess as sp
import time
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

CONFIG = Path.home() / ".config/snuffle/asc.json"


def token(config):
    # Use macOS CryptoKit. Pass the private key through stdin, never argv or the environment.
    signer = """
import CryptoKit
import Foundation
func encode(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}
let input = try JSONDecoder().decode([String:String].self, from: FileHandle.standardInput.readDataToEndOfFile())
let key = try P256.Signing.PrivateKey(pemRepresentation: input["pem"]!)
let header = ["alg": "ES256", "kid": input["key"]!, "typ": "JWT"]
let now = Int(Date().timeIntervalSince1970)
var claims: [String:Any] = ["iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"]
if let issuer = input["issuer"] { claims["iss"] = issuer } else { claims["sub"] = "user" }
let body = try [header, claims].map { try encode(JSONSerialization.data(withJSONObject: $0)) }.joined(separator: ".")
print(try body + "." + encode(key.signature(for: Data(body.utf8)).rawRepresentation))
"""
    values = {"key": config["key"], "pem": Path(config["path"]).expanduser().read_text().strip()}
    if config.get("issuer"):
        values["issuer"] = config["issuer"]
    return sp.check_output(["xcrun", "swift", "-"], input=json.dumps(values), text=True,
                           stderr=sp.DEVNULL, timeout=60).strip()


def status(response):
    builds = response["data"]
    if not builds:
        return "NOT_VISIBLE"
    if len(builds) != 1:
        return "AMBIGUOUS"
    build = builds[0]
    state = build["attributes"]["processingState"]
    if state != "VALID":
        return state
    included = {(i["type"], i["id"]): i["attributes"] for i in response.get("included", [])}
    links = build["relationships"]
    detail = links["buildBetaDetail"]["data"]
    if not detail:
        return "PROCESSING"
    beta = included[("buildBetaDetails", detail["id"])]["internalBuildState"]
    if beta != "IN_BETA_TESTING":
        return beta
    for group in links["betaGroups"]["data"]:
        attrs = included[("betaGroups", group["id"])]
        if attrs["isInternalGroup"] and attrs["name"] == "Team":
            return "TESTING"
    return "NO_TEAM"


def wait(version, build):
    if not CONFIG.is_file():
        return "CHECK_TEAM_IN_BROWSER"
    config = json.loads(CONFIG.read_text())
    query = urlencode({"filter[app]": config["app"], "filter[preReleaseVersion.version]": version,
                       "filter[preReleaseVersion.platform]": "IOS", "filter[version]": build,
                       "include": "buildBetaDetail,betaGroups", "limit": 2})
    deadline = time.monotonic() + 600
    request = Request("https://api.appstoreconnect.apple.com/v1/builds?" + query,
                      headers={"Authorization": "Bearer " + token(config)})
    while time.monotonic() < deadline:
        try:
            with urlopen(request, timeout=15) as response:
                state = status(json.load(response))
            print("TestFlight:", state)
            if state not in ("NOT_VISIBLE", "PROCESSING", "READY_FOR_BETA_TESTING", "NO_TEAM"):
                return state
        except HTTPError as error:
            if error.code < 500 and error.code != 429:
                return "CHECK_TEAM_IN_BROWSER"
        except (URLError, TimeoutError):
            pass
        time.sleep(20)
    return "CHECK_TEAM_IN_BROWSER"
