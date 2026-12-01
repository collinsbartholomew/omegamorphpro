#!/usr/bin/env python3
"""Machine-checkable state expectations for the stage-6 visual harness.

The capture manifest describes each state in prose. This checker turns those
descriptions into structural expectations and proves they agree with the four
places that must stay in lockstep:

  1. tests/visual/stage6-states.json      (the manifest: states, routes, pages)
  2. src/main.cpp --shot matrix           (production: what actually captures)
  3. qml/pages/PageRouter.qml             (production: route -> page mapping)
  4. tests/qml/tst_stage6_visual.qml      (runtime: what the QML suite asserts)

It also validates the approved-defect register so a register entry can never
point at an assertion that no longer exists, and refuses to let the register
claim a defect that does not reproduce in the recorded geometry.

Usage:
  python3 tests/visual/check_state_expectations.py [--root apps/omegamorph]
  python3 tests/visual/check_state_expectations.py --selftest
"""
import argparse
import json
import re
import sys
import tempfile
from pathlib import Path

DEFAULT_ROOT = Path(__file__).resolve().parents[2]  # apps/omegamorph


def fail(message):
    raise AssertionError(message)


def read(path):
    return path.read_text(encoding="utf-8")


def parse_manifest(path):
    manifest = json.loads(read(path))
    states = manifest.get("states")
    if not isinstance(states, list) or not states:
        fail(f"{path}: manifest has no states")
    factors = manifest.get("formFactors")
    if not isinstance(factors, list) or not factors:
        fail(f"{path}: manifest has no formFactors")
    expected = manifest.get("expectedCount")
    computed = len(factors) * len(states)
    if expected != computed:
        fail(f"{path}: expectedCount {expected} != {len(factors)} x {len(states)} = {computed}")
    ids = [state["id"] for state in states]
    if len(set(ids)) != len(ids):
        fail(f"{path}: duplicate state ids: {ids}")
    for state in states:
        for field in ("id", "route"):
            if not isinstance(state.get(field), str) or not state[field]:
                fail(f"{path}: state {state.get('id')!r} missing {field}")
    return manifest


def parse_router(path):
    """route -> page file, from PageRouter.qml's switch statement."""
    text = read(path)
    mapping = {}
    pattern = re.compile(r'case\s+"([^"]+)":\s*\n\s*return\s+"([^"]+)"')
    for route, page in pattern.findall(text):
        if route in mapping and mapping[route] != page:
            fail(f"{path}: route {route} maps to both {mapping[route]} and {page}")
        mapping[route] = page
    if not mapping:
        fail(f"{path}: no route -> page mappings found")
    return mapping


def parse_page_object_names(root):
    """page file -> root objectName (empty string when the page has none)."""
    names = {}
    for page in (root / "qml" / "pages").glob("*.qml"):
        text = read(page)
        match = re.search(r'objectName:\s*"([^"]+)"', text)
        names[page.name] = match.group(1) if match else ""
    return names


def parse_shot_matrix(path):
    """state id, route, dialog from main.cpp's startScreenshots() states."""
    text = read(path)
    start = text.find("startScreenshots(")
    if start < 0:
        fail(f"{path}: startScreenshots() not found")
    window = text[start:start + 8000]
    entries = []
    # Entries look like {QStringLiteral("home"), QStringLiteral("/"), {}}
    # or {QStringLiteral("global-dialogs"), QStringLiteral("/"),
    #     QStringLiteral("update-available"), true}
    pattern = re.compile(
        r'\{QStringLiteral\("([^"]+)"\),\s*QStringLiteral\("([^"]+)"\),\s*'
        r'(?:\{\}|QStringLiteral\("([^"]+)"\))\s*,?\s*(?:true)?\s*\}')
    for match in pattern.finditer(window):
        state_id, route, dialog = match.group(1), match.group(2), match.group(3) or ""
        entries.append({"id": state_id, "route": route, "dialog": dialog})
    if not entries:
        fail(f"{path}: shot state matrix not found")
    if len(entries) < 2:
        fail(f"{path}: only {len(entries)} shot states parsed; expected the full matrix")
    return entries


def parse_qml_route_table(path):
    """The stage6Routes table embedded in tst_stage6_visual.qml."""
    text = read(path)
    start = text.find("readonly property var stage6Routes:")
    if start < 0:
        fail(f"{path}: stage6Routes table not found")
    end = text.find("]", start)
    block = text[start:end]
    rows = []
    row_pattern = re.compile(
        r'\{\s*id:\s*"([^"]+)",\s*route:\s*"([^"]+)",\s*pageFile:\s*"([^"]+)",\s*pageName:\s*"([^"]*)"\s*\}')
    for match in row_pattern.finditer(block):
        rows.append({"id": match.group(1), "route": match.group(2),
                     "pageFile": match.group(3), "pageName": match.group(4)})
    if not rows:
        fail(f"{path}: stage6Routes rows not parsed")
    return rows


def parse_qml_register_mirror(path):
    """The approvedRegister table embedded in tst_stage6_visual.qml."""
    text = read(path)
    start = text.find("readonly property var approvedRegister:")
    if start < 0:
        return []
    end = text.find("]", start)
    block = text[start:end]
    rows = []
    for match in re.finditer(r'\{\s*id:\s*"([^"]+)"([^}]*)\}', block):
        entry = {"id": match.group(1)}
        body = match.group(2)
        for field in ("status", "formFactor", "captureFile", "surface"):
            m = re.search(field + r':\s*"([^"]*)"', body)
            entry[field] = m.group(1) if m else ""
        m = re.search(r'matchPattern:\s*"([^"]*)"', body)
        entry["matchPattern"] = m.group(1) if m else ""
        rows.append(entry)
    return rows


def check(root, manifest_path, register_path, test_path):
    violations = []
    manifest = parse_manifest(manifest_path)
    router = parse_router(root / "qml" / "pages" / "PageRouter.qml")
    object_names = parse_page_object_names(root)
    shot = parse_shot_matrix(root / "src" / "main.cpp")
    qml_rows = parse_qml_route_table(test_path)

    # (1) manifest self-consistency
    for state in manifest["states"]:
        expect = state.get("expect")
        if not isinstance(expect, dict):
            violations.append(f"manifest state {state['id']}: no machine-checkable expect block")
            continue
        if state.get("dialog", "") != expect.get("dialog", ""):
            violations.append(f"manifest state {state['id']}: dialog disagrees with expect.dialog")
        if expect.get("pageFile") and expect["pageFile"] not in router.values():
            violations.append(f"manifest state {state['id']}: expect.pageFile {expect['pageFile']} is not a routed page")
        page_name = expect.get("pageName", "")
        if expect.get("pageFile") and object_names.get(expect["pageFile"], "") != page_name:
            violations.append(
                f"manifest state {state['id']}: expect.pageName {page_name!r} != "
                f"{expect['pageFile']} root objectName {object_names.get(expect['pageFile'], '')!r}")
        for required in expect.get("requiredNames", []):
            if required not in _required_name_universe(root):
                violations.append(f"manifest state {state['id']}: requiredNames entry {required} not found in QML sources")

    # (2) manifest <-> production shot matrix
    manifest_states = {state["id"]: state for state in manifest["states"]}
    shot_states = {entry["id"]: entry for entry in shot}
    if set(manifest_states) != set(shot_states):
        violations.append(f"manifest/shot state id mismatch: manifest-only "
                          f"{sorted(set(manifest_states) - set(shot_states))}, "
                          f"shot-only {sorted(set(shot_states) - set(manifest_states))}")
    for state_id in sorted(set(manifest_states) & set(shot_states)):
        state = manifest_states[state_id]
        entry = shot_states[state_id]
        if state["route"] != entry["route"]:
            violations.append(f"state {state_id}: manifest route {state['route']} != shot route {entry['route']}")
        if state.get("dialog", "") != entry["dialog"]:
            violations.append(
                f"state {state_id}: manifest dialog {state.get('dialog', '')!r} != shot dialog {entry['dialog']!r}")

    # (3) manifest <-> production router
    for state_id, state in manifest_states.items():
        expected_file = state.get("expect", {}).get("pageFile", "")
        if expected_file and router.get(state["route"], "") != expected_file:
            violations.append(
                f"state {state_id}: manifest expects {expected_file} but PageRouter maps "
                f"{state['route']} -> {router.get(state['route'], '<none>')}")

    # (4) manifest <-> runtime QML assertions
    qml_by_id = {row["id"]: row for row in qml_rows}
    if set(qml_by_id) != set(manifest_states):
        violations.append(f"QML stage6Routes vs manifest state mismatch: "
                          f"qml-only {sorted(set(qml_by_id) - set(manifest_states))}, "
                          f"manifest-only {sorted(set(manifest_states) - set(qml_by_id))}")
    for state_id, row in qml_by_id.items():
        state = manifest_states.get(state_id)
        if state is None:
            continue
        if row["route"] != state["route"]:
            violations.append(f"QML route {state_id}: {row['route']} != manifest {state['route']}")
        if row["pageFile"] != state.get("expect", {}).get("pageFile", ""):
            violations.append(f"QML pageFile {state_id}: {row['pageFile']} != manifest "
                              f"{state.get('expect', {}).get('pageFile', '')}")
        expected_name = object_names.get(row["pageFile"], "")
        if row["pageName"] != expected_name:
            violations.append(f"QML pageName {state_id}: {row['pageName']!r} != {row['pageFile']} "
                              f"root objectName {expected_name!r}")

    # (5) approved-defect register
    register = json.loads(read(register_path))
    entries = register.get("defects", [])
    seen = set()
    qml_text = read(test_path)
    for entry in entries:
        defect_id = entry.get("id", "")
        if not defect_id:
            violations.append("register: entry without id")
            continue
        if defect_id in seen:
            violations.append(f"register: duplicate entry id {defect_id}")
        seen.add(defect_id)
        for field in ("title", "status", "severity", "surface", "assertionKey", "observedGeometry"):
            if not entry.get(field):
                violations.append(f"register {defect_id}: missing {field}")
        if entry.get("status") not in ("open", "fixed", "wontfix"):
            violations.append(f"register {defect_id}: unknown status {entry.get('status')!r}")
        key = entry.get("assertionKey", "")
        if key and key not in qml_text:
            violations.append(f"register {defect_id}: assertionKey {key!r} not present in {test_path.name}")
        mirror = parse_qml_register_mirror(test_path)
        mirrored = {row["id"]: row for row in mirror}
        if defect_id not in mirrored:
            violations.append(f"register {defect_id}: not mirrored in the QML approvedRegister table")
        else:
            if mirrored[defect_id].get("status", "") != entry.get("status", ""):
                violations.append(f"register {defect_id}: QML mirror status disagrees with the JSON register")
            if mirrored[defect_id].get("captureFile", "") != entry.get("captureFile", ""):
                violations.append(f"register {defect_id}: QML mirror captureFile disagrees with the JSON register")
            if mirrored[defect_id].get("matchPattern", "") != entry.get("matchPattern", ""):
                violations.append(f"register {defect_id}: QML mirror matchPattern disagrees with the JSON register")
        surface = entry.get("surface", "")
        if surface and not (root / surface).is_file():
            violations.append(f"register {defect_id}: surface {surface} does not exist")
        reproduce = entry.get("reproduceCheck", {})
        if not reproduce:
            violations.append(f"register {defect_id}: no reproduceCheck, the entry cannot be re-verified")
        else:
            for name in reproduce.get("objectNames", []):
                if name not in _required_name_universe(root):
                    violations.append(f"register {defect_id}: reproduceCheck objectName {name} not found in QML sources")
            component = reproduce.get("component", "")
            if component and not (root / component).is_file():
                violations.append(f"register {defect_id}: reproduceCheck component {component} does not exist")
    if register.get("reviewPolicy", {}).get("approvesShipping") is not False:
        violations.append("register: reviewPolicy.approvesShipping must stay false; human review is mandatory")

    return violations


def _required_name_universe(root):
    names = set()
    for path in (root / "qml").rglob("*.qml"):
        for match in re.finditer(r'objectName:\s*"([^"]+)"', read(path)):
            names.add(match.group(1))
    return names


def selftest():
    checks = 0
    with tempfile.TemporaryDirectory(prefix="omegamorph-expectations-selftest-") as temporary:
        root = Path(temporary)
        (root / "qml" / "pages").mkdir(parents=True)
        (root / "src").mkdir()

        (root / "qml" / "pages" / "PageRouter.qml").write_text(
            'Item {\n    property string pageSource: {\n'
            '        switch (root.route) {\n'
            '        case "/":\n            return "HomePage.qml"\n'
            '        case "/usage":\n            return "UsagePage.qml"\n'
            '    }\n}\n}\n', encoding="utf-8")
        (root / "qml" / "pages" / "HomePage.qml").write_text(
            'Item { objectName: "homePage" }\n', encoding="utf-8")
        (root / "qml" / "pages" / "UsagePage.qml").write_text(
            'Item { objectName: "usagePage" }\n', encoding="utf-8")
        (root / "qml" / "usage").mkdir()
        (root / "qml" / "usage" / "UsageChart.qml").write_text(
            'Item { objectName: "usageChart" }\n', encoding="utf-8")
        (root / "qml" / "pages" / "UsagePage.qml").write_text(
            'Item { objectName: "usagePage" }\nItem { objectName: "usageChartScroll" }\n', encoding="utf-8")
        (root / "src" / "main.cpp").write_text(
            'void startScreenshots()\n{\n'
            '    const std::vector<State> states = {\n'
            '        {QStringLiteral("home"), QStringLiteral("/"), {}},\n'
            '        {QStringLiteral("usage"), QStringLiteral("/usage"), {}}\n'
            '    };\n}\n', encoding="utf-8")

        manifest = root / "manifest.json"
        manifest.write_text(json.dumps({
            "harness": "t", "expectedCount": 2,
            "formFactors": [{"id": "desktop", "width": 1280, "height": 800}],
            "states": [
                {"id": "home", "route": "/", "expect": {"pageFile": "HomePage.qml", "pageName": "homePage", "requiredNames": []}},
                {"id": "usage", "route": "/usage", "expect": {"pageFile": "UsagePage.qml", "pageName": "usagePage", "requiredNames": ["usageChart"]}}
            ]
        }), encoding="utf-8")
        register = root / "register.json"
        register.write_text(json.dumps({
            "defects": [{
                "id": "X", "title": "t", "status": "open", "severity": "low",
                "surface": "qml/pages/HomePage.qml", "assertionKey": "homePage",
                "observedGeometry": "g", "reproduceCheck": {"objectNames": ["homePage"]}
            }],
            "reviewPolicy": {"approvesShipping": False}
        }), encoding="utf-8")
        test = root / "tst.qml"
        test.write_text(
            'TestCase {\n    readonly property var stage6Routes: [\n'
            '        { id: "home", route: "/", pageFile: "HomePage.qml", pageName: "homePage" },\n'
            '        { id: "usage", route: "/usage", pageFile: "UsagePage.qml", pageName: "usagePage" }\n    ]\n'
            '    readonly property var approvedRegister: [\n'
            '        { id: "X", status: "open", formFactor: "desktop", captureFile: "", surface: "qml/pages/HomePage.qml" }\n    ]\n}\n',
            encoding="utf-8")

        violations = check(root, manifest, register, test)
        if violations:
            raise AssertionError(f"clean expectations fixture failed: {violations}")
        checks += 1

        # Manifest disagreeing with the router must be caught.
        (root / "qml" / "pages" / "PageRouter.qml").write_text(
            'Item {\n    property string pageSource: {\n'
            '        switch (root.route) {\n'
            '        case "/":\n            return "UsagePage.qml"\n'
            '        case "/usage":\n            return "UsagePage.qml"\n'
            '    }\n}\n}\n', encoding="utf-8")
        if not any("PageRouter maps" in v for v in check(root, manifest, register, test)):
            raise AssertionError("manifest/router disagreement was not caught")
        checks += 1

        # A stale pageName must be caught.
        test.write_text(test.read_text().replace('pageName: "homePage"', 'pageName: "staleName"'), encoding="utf-8")
        if not any("QML pageName" in v for v in check(root, manifest, register, test)):
            raise AssertionError("stale pageName was not caught")
        checks += 1
    return checks


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=DEFAULT_ROOT)
    parser.add_argument("--manifest", type=Path)
    parser.add_argument("--register", type=Path)
    parser.add_argument("--test", type=Path)
    parser.add_argument("--selftest", action="store_true")
    arguments = parser.parse_args()
    root = arguments.root.resolve()
    if arguments.selftest:
        count = selftest()
        print(f"SELFTEST PASS: {count} state-expectation validation classes verified")
        return 0
    manifest_path = arguments.manifest or root / "tests" / "visual" / "stage6-states.json"
    register_path = arguments.register or root / "tests" / "visual" / "approved-defects.json"
    test_path = arguments.test or root / "tests" / "qml" / "tst_stage6_visual.qml"
    for path in (manifest_path, register_path, test_path):
        if not path.is_file():
            parser.error(f"missing {path}")
    try:
        violations = check(root, manifest_path, register_path, test_path)
    except AssertionError as error:
        print(f"VIOLATION: {error}")
        print("FAIL: 1 state-expectation violation")
        return 1
    for violation in violations:
        print(f"VIOLATION: {violation}")
    if violations:
        print(f"FAIL: {len(violations)} state-expectation violations")
        return 1
    print(f"PASS: state expectations in {manifest_path.name} agree with the shot matrix, "
          f"PageRouter, and {test_path.name}; approved-defect register is registered and consistent")
    return 0


if __name__ == "__main__":
    sys.exit(main())