#!/usr/bin/env python3
"""Static packaging tests; these do not build, sign, or launch a macOS app."""

import importlib.util
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
INFO_PLIST = HERE / "Info.plist"
ENTITLEMENTS_PLIST = HERE / "entitlements.plist"
PACKAGE = HERE / "package.sh"
VALIDATOR_PATH = HERE / "validate_bundle.py"
SIGNER_PATH = HERE / "sign_bundle.py"
MACHO64 = b"\xcf\xfa\xed\xfe"


def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


validator = load_module("omegamorph_macos_validate", VALIDATOR_PATH)
signer = load_module("omegamorph_macos_sign", SIGNER_PATH)


def load_plist(path):
    with path.open("rb") as stream:
        return plistlib.load(stream)


def expanded_info(product_id="secondary"):
    info = load_plist(INFO_PLIST)
    product_scheme = validator.product_uri_scheme(product_id)
    # Model ConfigureMacOSInfoPlist: preserve the configured identifier in its
    # metadata key, lowercase a valid scheme, and omit invalid/duplicate handlers.
    for entry in info["CFBundleURLTypes"]:
        schemes = []
        for scheme in entry["CFBundleURLSchemes"]:
            if scheme == "${OMEGAMORPH_PRODUCT_ID}":
                if product_scheme and product_scheme != "omegamorph":
                    schemes.append(product_scheme)
            else:
                schemes.append(scheme)
        entry["CFBundleURLSchemes"] = schemes

    replacements = {
        "${MACOSX_BUNDLE_BUNDLE_NAME}": "OmegaMorph",
        "${MACOSX_BUNDLE_EXECUTABLE_NAME}": "OmegaMorph",
        "${MACOSX_BUNDLE_GUI_IDENTIFIER}": "com.omegarevelation.omegamorph",
        "${MACOSX_BUNDLE_SHORT_VERSION_STRING}": "1.0.0",
        "${MACOSX_BUNDLE_BUNDLE_VERSION}": "1.0.0",
        "${OMEGAMORPH_PRODUCT_ID}": product_id,
    }

    def expand(value):
        if isinstance(value, dict):
            return {key: expand(item) for key, item in value.items()}
        if isinstance(value, list):
            return [expand(item) for item in value]
        if isinstance(value, str):
            for placeholder, replacement in replacements.items():
                value = value.replace(placeholder, replacement)
            return value
        return value

    return expand(info)


def write_info(app, info):
    contents = app / "Contents"
    contents.mkdir(parents=True, exist_ok=True)
    with (contents / "Info.plist").open("wb") as stream:
        plistlib.dump(info, stream)


def url_schemes(info):
    return [
        scheme
        for entry in info.get("CFBundleURLTypes", [])
        for scheme in entry.get("CFBundleURLSchemes", [])
    ]


class PlistTests(unittest.TestCase):
    def validate(self, info):
        with tempfile.TemporaryDirectory(prefix="omegamorph-macos-plist-") as temporary:
            app = Path(temporary) / "OmegaMorph.app"
            write_info(app, info)
            with mock.patch.object(validator, "command_output", return_value="OK"):
                return validator.validate_plist(app)

    def test_template_declares_camera_microphone_and_both_schemes(self):
        info = load_plist(INFO_PLIST)
        self.assertTrue(info["NSCameraUsageDescription"].strip())
        self.assertTrue(info["NSMicrophoneUsageDescription"].strip())
        self.assertEqual(info["OmegaMorphProductIdentifier"], "${OMEGAMORPH_PRODUCT_ID}")
        self.assertIn("omegamorph", url_schemes(info))
        self.assertIn("${OMEGAMORPH_PRODUCT_ID}", url_schemes(info))

    def test_expanded_plist_passes_camera_microphone_and_product_validation(self):
        info = self.validate(expanded_info())
        self.assertEqual(info["OmegaMorphProductIdentifier"], "secondary")
        self.assertEqual(url_schemes(info), ["omegamorph", "secondary"])

    def test_configured_product_scheme_comparison_is_case_insensitive(self):
        info = expanded_info("Secondary")
        info["CFBundleURLTypes"][0]["CFBundleURLSchemes"][1] = "secondary"
        self.validate(info)

    def test_missing_empty_whitespace_and_nonstring_microphone_fail(self):
        mutations = ("missing", "empty", "whitespace", "non-string")
        for mutation in mutations:
            with self.subTest(mutation=mutation):
                info = expanded_info()
                if mutation == "missing":
                    del info["NSMicrophoneUsageDescription"]
                elif mutation == "empty":
                    info["NSMicrophoneUsageDescription"] = ""
                elif mutation == "whitespace":
                    info["NSMicrophoneUsageDescription"] = " \t\n"
                else:
                    info["NSMicrophoneUsageDescription"] = True
                with self.assertRaisesRegex(RuntimeError, "NSMicrophoneUsageDescription"):
                    self.validate(info)

    def test_missing_empty_whitespace_and_nonstring_camera_fail(self):
        for value in (None, "", " \t\n", False):
            with self.subTest(value=value):
                info = expanded_info()
                if value is None:
                    del info["NSCameraUsageDescription"]
                else:
                    info["NSCameraUsageDescription"] = value
                with self.assertRaisesRegex(RuntimeError, "NSCameraUsageDescription"):
                    self.validate(info)

    def test_valid_product_uri_policy_boundaries(self):
        for product, expected in (
            ("p" * 63, ["omegamorph", "p" * 63]),
            ("OmegaMorph", ["omegamorph"]),
            ("OFF", ["omegamorph", "off"]),
        ):
            with self.subTest(product=product):
                info = expanded_info(product)
                self.assertEqual(url_schemes(info), expected)
                self.assertEqual(self.validate(info)["OmegaMorphProductIdentifier"], product)

    def test_uri_invalid_products_use_explicit_omegamorph_only_metadata(self):
        for product in ("bad_slot", "p" * 64):
            with self.subTest(product=product):
                info = expanded_info(product)
                self.assertEqual(info["OmegaMorphProductIdentifier"], product)
                self.assertEqual(validator.product_uri_scheme(product), "")
                self.assertEqual(url_schemes(info), ["omegamorph"])
                self.assertEqual(self.validate(info), info)

    def test_uri_invalid_products_reject_bogus_handlers(self):
        for product in ("bad_slot", "p" * 64):
            for handler in (product, "foreign"):
                with self.subTest(product=product, handler=handler):
                    info = expanded_info(product)
                    info["CFBundleURLTypes"][0]["CFBundleURLSchemes"].append(handler)
                    expected = "invalid or unexpanded" if handler == product else "must be exactly"
                    with self.assertRaisesRegex(RuntimeError, expected):
                        self.validate(info)

    def test_missing_mismatched_extra_and_duplicate_schemes_fail(self):
        for mutation in ("missing", "mismatched", "extra", "duplicate"):
            with self.subTest(mutation=mutation):
                info = expanded_info()
                if mutation == "missing":
                    info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] = ["omegamorph"]
                    expected = "secondary"
                elif mutation == "mismatched":
                    info["OmegaMorphProductIdentifier"] = "renamed-slot"
                    expected = "renamed-slot"
                elif mutation == "extra":
                    info["CFBundleURLTypes"][0]["CFBundleURLSchemes"].append("foreign")
                    expected = "must be exactly"
                else:
                    info["CFBundleURLTypes"][0]["CFBundleURLSchemes"].append("secondary")
                    expected = "duplicate URL schemes"
                with self.assertRaisesRegex(RuntimeError, expected):
                    self.validate(info)

    def test_missing_unexpanded_and_malformed_product_ids_fail(self):
        for mutation, value, expected in (
            ("missing", None, "OmegaMorphProductIdentifier"),
            ("unexpanded", "${OMEGAMORPH_PRODUCT_ID}", "unexpanded"),
            ("empty", "", "OmegaMorphProductIdentifier"),
            ("invalid-character", "bad scheme", "1-64 character"),
            ("too-long", "a" * 65, "1-64 character"),
            ("primary-product", "livemorph", "secondary product slot"),
        ):
            with self.subTest(mutation=mutation):
                info = expanded_info(value) if value is not None else expanded_info()
                if value is None:
                    del info["OmegaMorphProductIdentifier"]
                with self.assertRaisesRegex(RuntimeError, expected):
                    self.validate(info)

    def test_invalid_or_unexpanded_declared_url_scheme_fails(self):
        for scheme in ("bad scheme", "bad_slot", "${OMEGAMORPH_PRODUCT_ID}", ""):
            with self.subTest(scheme=scheme):
                info = expanded_info()
                info["CFBundleURLTypes"][0]["CFBundleURLSchemes"].append(scheme)
                with self.assertRaisesRegex(RuntimeError, "invalid or unexpanded URL scheme"):
                    self.validate(info)

    def test_entitlements_remain_empty(self):
        self.assertEqual(load_plist(ENTITLEMENTS_PLIST), {})


class QtLayoutTests(unittest.TestCase):
    def make_app(self, temporary, qt_conf):
        app = Path(temporary) / "OmegaMorph.app"
        contents = app / "Contents"
        plugin = contents / "PlugIns" / "platforms" / "libqcocoa.dylib"
        plugin.parent.mkdir(parents=True)
        plugin.write_bytes(MACHO64)
        for relative in validator.REQUIRED_QML_DIRECTORIES:
            (contents / "Resources" / "qml" / relative).mkdir(parents=True, exist_ok=True)
        if qt_conf is not None:
            (contents / "Resources" / "qt.conf").write_text(qt_conf, encoding="utf-8")
        return app

    def test_standard_macdeployqt_configuration_passes(self):
        with tempfile.TemporaryDirectory(prefix="omegamorph-macos-qt-") as temporary:
            app = self.make_app(
                temporary,
                "[Paths]\nPlugins = PlugIns\nImports = Resources/qml\nQmlImports = Resources/qml\n",
            )
            validator.validate_qt_layout(app)

    def test_qt6_12_bundle_without_qt_conf_passes(self):
        # Qt 6.12+ macdeployqt no longer writes a qt.conf; the bundle layout
        # itself must be accepted, and the platform plugin must still be there.
        with tempfile.TemporaryDirectory(prefix="omegamorph-macos-qt-") as temporary:
            app = self.make_app(temporary, None)
            validator.validate_qt_layout(app)

    def test_missing_cocoa_platform_plugin_fails(self):
        with tempfile.TemporaryDirectory(prefix="omegamorph-macos-qt-") as temporary:
            app = self.make_app(temporary, None)
            (app / "Contents" / "PlugIns" / "platforms" / "libqcocoa.dylib").unlink()
            with self.assertRaisesRegex(RuntimeError, "macdeployqt layout is incomplete"):
                validator.validate_qt_layout(app)

    def test_missing_qml_module_directory_fails(self):
        with tempfile.TemporaryDirectory(prefix="omegamorph-macos-qt-") as temporary:
            app = self.make_app(temporary, None)
            (app / "Contents" / "Resources" / "qml" / "QtMultimedia").rmdir()
            with self.assertRaisesRegex(RuntimeError, "Required QML module directory is missing"):
                validator.validate_qt_layout(app)

    def test_host_dependent_escaping_and_decoy_qt_paths_fail(self):
        cases = (
            ("[Paths]\nPlugins = /opt/Qt/plugins\n", "build-host dependent"),
            ("[Paths]\nPrefix = ../..\n", "escapes the app"),
            ("[Paths]\nPlugins = $HOME/Qt/plugins\n", "environment expansion"),
            ("[Paths]\nQml2Imports = Resources/other-qml\n", "does not select"),
            ("[Paths]\nQmlImports = Resources/other-qml\n", "does not select"),
            ("[Paths]\nqmlimports = Resources/other-qml\n", "does not select"),
            ("Plugins = PlugIns\n", "Cannot parse relocatable Qt configuration"),
        )
        for qt_conf, expected in cases:
            with self.subTest(qt_conf=qt_conf):
                with tempfile.TemporaryDirectory(prefix="omegamorph-macos-qt-") as temporary:
                    app = self.make_app(temporary, qt_conf)
                    with self.assertRaisesRegex(RuntimeError, expected):
                        validator.validate_qt_layout(app)


class RelocationTests(unittest.TestCase):
    def test_relocatable_install_names_pass_and_host_or_bare_names_fail(self):
        binary = Path("/fixture/OmegaMorph.app/Contents/Frameworks/libfoo.dylib")
        for install_name in (
            "@rpath/libfoo.dylib",
            "@loader_path/libfoo.dylib",
            "@executable_path/../Frameworks/libfoo.dylib",
        ):
            with self.subTest(install_name=install_name):
                output = f"{binary}:\n{install_name}\n"
                with mock.patch.object(validator, "command_output", return_value=output):
                    validator.validate_install_names([binary])
        for install_name, expected in (
            ("/opt/Qt/lib/libfoo.dylib", "Absolute install name"),
            ("libfoo.dylib", "Non-relocatable install name"),
            ("../lib/libfoo.dylib", "Non-relocatable install name"),
        ):
            with self.subTest(install_name=install_name):
                output = f"{binary}:\n{install_name}\n"
                with mock.patch.object(validator, "command_output", return_value=output):
                    with self.assertRaisesRegex(RuntimeError, expected):
                        validator.validate_install_names([binary])

    def make_livekit_app(self, temporary):
        app = (Path(temporary) / "OmegaMorph.app").resolve()
        main = app / "Contents" / "MacOS" / "OmegaMorph"
        livekit = app / "Contents" / "Frameworks" / "liblivekit.dylib"
        ffi = app / "Contents" / "Frameworks" / "liblivekit_ffi.dylib"
        for binary in (main, livekit, ffi):
            binary.parent.mkdir(parents=True, exist_ok=True)
            binary.write_bytes(MACHO64)
        dependencies = {
            main: ["/usr/lib/libSystem.B.dylib", "@rpath/liblivekit.dylib"],
            livekit: ["@rpath/liblivekit.dylib", "@rpath/liblivekit_ffi.dylib", "/usr/lib/libc++.1.dylib"],
            ffi: ["@rpath/liblivekit_ffi.dylib"],
        }
        rpaths = {
            main: ["@executable_path/../Frameworks"],
            livekit: ["@loader_path"],
            ffi: ["@loader_path"],
        }
        return app, main, [main, livekit, ffi], dependencies, rpaths

    def test_livekit_dependency_graph_resolves_inside_bundle(self):
        with tempfile.TemporaryDirectory(prefix="omegamorph-macos-rpath-") as temporary:
            app, main, binaries, dependency_map, rpath_map = self.make_livekit_app(temporary)
            with mock.patch.object(validator, "dependencies", side_effect=dependency_map.__getitem__), \
                    mock.patch.object(validator, "rpaths", side_effect=rpath_map.__getitem__):
                all_dependencies, system = validator.validate_dependency_graph(app, main, binaries)
            self.assertEqual(all_dependencies, dependency_map)
            self.assertEqual(system, ["/usr/lib/libSystem.B.dylib", "/usr/lib/libc++.1.dylib"])
            livekit = validator.validate_livekit(app, binaries, all_dependencies, "required")
            self.assertEqual(livekit["status"], "passed")

    def test_absolute_external_unresolved_and_absolute_rpath_dependencies_fail(self):
        for mutation, expected in (
            ("absolute", "Build-host/system-external dependency"),
            ("unresolved", "Unresolved bundled dependency"),
            ("rpath", "Non-relocatable LC_RPATH"),
        ):
            with self.subTest(mutation=mutation):
                with tempfile.TemporaryDirectory(prefix="omegamorph-macos-rpath-") as temporary:
                    app, main, binaries, dependency_map, rpath_map = self.make_livekit_app(temporary)
                    if mutation == "absolute":
                        dependency_map[main][1] = "/opt/livekit/liblivekit.dylib"
                    elif mutation == "unresolved":
                        dependency_map[main][1] = "@rpath/libmissing.dylib"
                    else:
                        rpath_map[main] = ["/opt/Qt/lib"]
                    with mock.patch.object(validator, "dependencies", side_effect=dependency_map.__getitem__), \
                            mock.patch.object(validator, "rpaths", side_effect=rpath_map.__getitem__):
                        with self.assertRaisesRegex(RuntimeError, expected):
                            validator.validate_dependency_graph(app, main, binaries)


class SigningInventoryTests(unittest.TestCase):
    def test_nested_macho_is_signed_before_its_framework_and_main_is_last_by_omission(self):
        with tempfile.TemporaryDirectory(prefix="omegamorph-macos-signing-") as temporary:
            app = (Path(temporary) / "OmegaMorph.app").resolve()
            main = app / "Contents" / "MacOS" / "OmegaMorph"
            framework = app / "Contents" / "Frameworks" / "Foo.framework"
            dylib = framework / "Versions" / "A" / "Foo"
            for binary in (main, dylib):
                binary.parent.mkdir(parents=True, exist_ok=True)
                binary.write_bytes(MACHO64)
            candidates = signer.signing_candidates(app, main)
            self.assertNotIn(main, candidates)
            self.assertLess(candidates.index(dylib), candidates.index(framework))

    def test_external_symlink_is_rejected_before_signing(self):
        with tempfile.TemporaryDirectory(prefix="omegamorph-macos-signing-") as temporary:
            root = Path(temporary)
            app = (root / "OmegaMorph.app").resolve()
            main = app / "Contents" / "MacOS" / "OmegaMorph"
            main.parent.mkdir(parents=True)
            main.write_bytes(MACHO64)
            external = root / "External.dylib"
            external.write_bytes(MACHO64)
            link = app / "Contents" / "Frameworks" / "External.dylib"
            link.parent.mkdir(parents=True)
            link.symlink_to(external)
            with self.assertRaisesRegex(RuntimeError, "outside the app"):
                signer.signing_candidates(app, main)


class ScriptTests(unittest.TestCase):
    def test_mocked_qt_preflight_rejects_mismatched_kit_and_old_qt(self):
        for mismatch, version, expected in (
            (True, "6.12.0", "same Qt bin directory"),
            (False, "6.11.2", "Qt 6.11.2 is too old"),
        ):
            with self.subTest(mismatch=mismatch, version=version):
                with tempfile.TemporaryDirectory(prefix="omegamorph-macos-preflight-") as temporary:
                    root = Path(temporary)
                    tools = root / "tools"
                    tools.mkdir()
                    for name in (
                        "otool", "install_name_tool", "lipo", "codesign", "plutil",
                        "security", "ditto", "hdiutil", "xcrun", "spctl",
                    ):
                        tool = tools / name
                        tool.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
                        tool.chmod(0o755)
                    uname = tools / "uname"
                    uname.write_text("#!/bin/sh\nprintf 'Darwin\\n'\n", encoding="utf-8")
                    uname.chmod(0o755)

                    qt_bin = root / "qt" / "bin"
                    qt_bin.mkdir(parents=True)
                    deploy_bin = root / "other-qt" / "bin" if mismatch else qt_bin
                    deploy_bin.mkdir(parents=True, exist_ok=True)
                    qmake = qt_bin / "qmake6"
                    qmake.write_text(
                        "#!/bin/sh\n"
                        "case \"${1:-} ${2:-}\" in\n"
                        f"  '-query QT_VERSION') printf '{version}\\n' ;;\n"
                        f"  '-query QT_INSTALL_PREFIX') printf '{root / 'qt'}\\n' ;;\n"
                        "  *) exit 2 ;;\n"
                        "esac\n",
                        encoding="utf-8",
                    )
                    qmake.chmod(0o755)
                    macdeployqt = deploy_bin / "macdeployqt"
                    macdeployqt.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
                    macdeployqt.chmod(0o755)

                    main = root / "build" / "OmegaMorph.app" / "Contents" / "MacOS" / "OmegaMorph"
                    main.parent.mkdir(parents=True)
                    main.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
                    main.chmod(0o755)
                    environment = os.environ.copy()
                    environment.update({
                        "PATH": f"{tools}:/usr/bin:/bin",
                        "LIVEKIT": "off",
                        "QTDIR": str(root / "qt"),
                        "QMAKE": str(qmake),
                        "MACDEPLOYQT": str(macdeployqt),
                        "DIST_DIR": str(root / "dist"),
                    })
                    result = subprocess.run(
                        ["bash", str(PACKAGE), str(main.parents[2])],
                        check=False, text=True, capture_output=True, env=environment,
                    )
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(expected, result.stderr)
                    self.assertFalse((root / "dist").exists())

    def test_shell_and_python_syntax(self):
        subprocess.run(["bash", "-n", str(PACKAGE)], check=True)
        for path in (VALIDATOR_PATH, SIGNER_PATH, Path(__file__)):
            compile(path.read_text(encoding="utf-8"), str(path), "exec")

    @unittest.skipIf(sys.platform == "darwin", "non-Darwin refusal test")
    def test_apple_tools_are_not_invoked_on_linux(self):
        commands = (
            (["bash", str(PACKAGE)], "must run on macOS"),
            ([sys.executable, str(VALIDATOR_PATH), "/unused", "--signature", "adhoc"], "must run on macOS"),
            ([sys.executable, str(SIGNER_PATH), "/unused", "--mode", "adhoc"], "only on macOS"),
        )
        for command, expected in commands:
            with self.subTest(command=command[1]):
                result = subprocess.run(command, check=False, text=True, capture_output=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(expected, result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
