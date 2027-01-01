#!/usr/bin/env python3

import atexit
import base64
from concurrent.futures import ProcessPoolExecutor, as_completed
import fcntl
import functools
import hashlib
import json
import multiprocessing
import os
from pathlib import Path
import plistlib
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest


REPOSITORY = Path(__file__).resolve().parent.parent

TEST_MESSAGE = "fixture-disk-image"
TEST_PUBLIC_KEY = "YLwQ19H61z4gE5jHGdvMaaA6cCLUqyGa060rOqyDJng="
TEST_WRONG_PUBLIC_KEY = "NEJLM7VIaGmlmjdaXiluh0dHuPq7WxaTdzZwTBkYqi0="
TEST_SIGNATURE = (
    "ANVQK/g7fLDRv8GY80nnflyAZRhPiiLvXo1rS1lnQ2d4VsGEdJZpLUou0H5zJDvE"
    "wDDgQX9VshrEfCoF5kYhCA=="
)

HOST_VERSION = "26.12.19.1"
RELEASE_DATE = "2026-12-19"
CANONICAL_FEED_URL = (
    "https://github.com/xonika9/bufer-macos/releases/latest/download/appcast.xml"
)
REPOSITORY_URL = "https://github.com/xonika9/bufer-macos"
DMG_NAME = f"Bufer-{HOST_VERSION}.dmg"

LOCALIZATION_TABLES = {
    ("ru", "Localizable.strings"): '"history.title" = "История буфера обмена";\n',
    ("en", "Localizable.strings"): '"history.title" = "Clipboard History";\n',
    ("ru", "InfoPlist.strings"): (
        '"CFBundleDisplayName" = "Bufer";\n'
        '"CFBundleName" = "Bufer";\n'
    ),
    ("en", "InfoPlist.strings"): (
        '"CFBundleDisplayName" = "Bufer";\n'
        '"CFBundleName" = "Bufer";\n'
    ),
}

WORKER_COUNT = 4

ROOT_SCRIPTS = (
    "release-metadata.sh",
    "release-checks.sh",
    "verify-release-artifacts.sh",
    "smoke-test-app.sh",
    "package-app.sh",
    "make-dmg.sh",
    "build-release-artifacts.sh",
    "next-version.sh",
)


def host_plist_values(version=HOST_VERSION):
    return {
        "CFBundleDevelopmentRegion": "ru",
        "CFBundleIdentifier": "dev.gotacat.Bufer",
        "CFBundleDisplayName": "Bufer",
        "CFBundleName": "Bufer",
        "CFBundleExecutable": "Bufer",
        "CFBundleIconFile": "Bufer.icns",
        "CFBundlePackageType": "APPL",
        "LSUIElement": True,
        "LSMinimumSystemVersion": "26.0",
        "SUFeedURL": CANONICAL_FEED_URL,
        "SUPublicEDKey": TEST_PUBLIC_KEY,
        "SUEnableAutomaticChecks": True,
        "SUAutomaticallyUpdate": False,
        "SUScheduledCheckInterval": 86400,
        "CFBundleShortVersionString": version,
        "CFBundleVersion": version,
    }


def write_executable(path, text):
    path.write_text(text)
    path.chmod(0o755)


GUARD_FIXTURE_SOURCES = (
    "Sources/Bufer/main.swift",
    "Sources/Bufer/App/AppDelegate.swift",
    "Sources/Bufer/History/CodeDetector.swift",
    "Sources/Bufer/History/EntryPreviewView.swift",
    "Sources/Bufer/History/HistoryActionCatalog.swift",
    "Sources/Bufer/History/HistoryFormatting.swift",
    "Sources/Bufer/History/HistoryMediaCache.swift",
    "Sources/Bufer/History/HistoryOverlaysView.swift",
    "Sources/Bufer/History/HistoryViewModel.swift",
    "Sources/Bufer/System/ClipboardMonitor.swift",
    "Sources/Bufer/System/LinkHTMLParser.swift",
    "Sources/Bufer/System/LinkMetadataFetcher.swift",
    "Sources/Bufer/System/PasteDispatcher.swift",
    "Sources/Bufer/System/SystemServices.swift",
    "Sources/Bufer/System/VisionImageExtractor.swift",
    "Sources/BuferCore/BuferConfig.swift",
    "Sources/BuferCore/BuferConstants.swift",
    "Sources/BuferCore/BuferPrivateStorage.swift",
    "Sources/BuferCore/ContentClassifier.swift",
    "Sources/BuferCore/HistoryStore.swift",
    "Sources/BuferCore/PrivacyFilter.swift",
    "Sources/BuferCore/RichTextExtractor.swift",
)

# Like the real tool, -quiet closes both output streams.
FAKE_HDIUTIL_QUIET = '''if (( ${@[(Ie)-quiet]} )); then
  exec >/dev/null 2>&1
fi
'''


def env_with_path(*bins, **extra):
    path = os.pathsep.join([*map(str, bins), os.environ["PATH"]])
    return dict(os.environ, PATH=path, **extra)


def release_check_env(fake_bin, build_marker):
    return env_with_path(fake_bin, BUILD_MARKER=str(build_marker))


def write_localization_tables(resources):
    for (language, filename), content in LOCALIZATION_TABLES.items():
        lproj = resources / f"{language}.lproj"
        lproj.mkdir(exist_ok=True)
        (lproj / filename).write_text(content)


@functools.lru_cache(maxsize=None)
def shared_fixture_root():
    temporary = tempfile.TemporaryDirectory(prefix="bufer-shared-fixtures-")
    atexit.register(temporary.cleanup)
    return Path(temporary.name)


@functools.lru_cache(maxsize=None)
def shared_python_bin():
    bin_dir = shared_fixture_root() / "python-bin"
    bin_dir.mkdir(exist_ok=True)
    shim = bin_dir / "python3"
    if not shim.is_symlink():
        os.symlink(sys.executable, shim)
    return bin_dir


@functools.lru_cache(maxsize=None)
def compile_stub_binaries():
    binaries = {}
    for architecture in ("arm64", "x86_64"):
        binary = shared_fixture_root() / architecture
        subprocess.run(
            ["clang", "-arch", architecture, "-x", "c", "-", "-o", str(binary)],
            input=b"int main(void) { return 0; }\n",
            check=True, capture_output=True, timeout=30,
        )
        binary.chmod(0o755)
        binaries[architecture] = binary
    return binaries


def universal_binary(output):
    stubs = compile_stub_binaries()
    subprocess.run(
        [
            "lipo", "-create", str(stubs["arm64"]), str(stubs["x86_64"]),
            "-output", str(output),
        ],
        check=True, capture_output=True, timeout=10,
    )
    return output


def populate_sparkle_framework(framework, universal=False):
    stub = compile_stub_binaries()["arm64"]
    version_dir = framework / "Versions/B"
    (version_dir / "Resources").mkdir(parents=True)
    for relative, package_type in (
        ("XPCServices/Downloader.xpc", "XPC!"),
        ("XPCServices/Installer.xpc", "XPC!"),
        ("Updater.app", "APPL"),
    ):
        helper = version_dir / relative
        (helper / "Contents/MacOS").mkdir(parents=True)
        shutil.copy(stub, helper / "Contents/MacOS" / helper.stem)
        (helper / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": f"fixture.Sparkle.{helper.stem}",
            "CFBundleExecutable": helper.stem,
            "CFBundlePackageType": package_type,
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        }))
    if universal:
        universal_binary(version_dir / "Sparkle")
    else:
        shutil.copy(stub, version_dir / "Sparkle")
    shutil.copy(stub, version_dir / "Autoupdate")
    (framework / "Versions/Current").symlink_to("B")
    for name in ("Sparkle", "Resources", "Autoupdate"):
        (framework / name).symlink_to(f"Versions/Current/{name}")
    (version_dir / "Resources/Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": "fixture.Sparkle",
        "CFBundleExecutable": "Sparkle",
        "CFBundlePackageType": "FMWK",
        "CFBundleShortVersionString": "1.0",
        "CFBundleVersion": "1",
    }))


class ReleaseScriptTests(unittest.TestCase):
    dmg_name = DMG_NAME
    signed_bundle_templates = {}

    @classmethod
    def setUpClass(cls):
        cls.stub_binaries = compile_stub_binaries()

    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="bufer-release-tests-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.scripts = self.root / "scripts"
        self.scripts.mkdir()
        for name in ROOT_SCRIPTS:
            shutil.copy2(REPOSITORY / "scripts" / name, self.scripts / name)
        # Fixture bundles are ad-hoc signed: the release certificate is not
        # available to tests, so only the identifier part of the check is kept.
        metadata = self.scripts / "release-metadata.sh"
        text, replaced = re.subn(
            r"(?m)^release_signing_requirement=.*$",
            """release_signing_requirement='identifier "dev.gotacat.Bufer"'""",
            metadata.read_text(),
        )
        self.assertEqual(replaced, 1)
        metadata.write_text(text)
        self.stub_nested_test_runner()
        resources = self.root / "Sources/Bufer/Resources"
        resources.mkdir(parents=True)
        (resources / "Bufer-Info.plist").write_bytes(
            plistlib.dumps(host_plist_values())
        )
        (resources / "Bufer.icns").write_bytes(b"fixture icon\n")
        write_localization_tables(resources)
        for relative in GUARD_FIXTURE_SOURCES:
            source = self.root / relative
            source.parent.mkdir(parents=True, exist_ok=True)
            source.write_text("// fixture source\n")
        (self.root / "Sources/Bufer/System/LinkMetadataFetcher.swift").write_text(
            "// fixture fetcher using URLSession\n"
        )
        self.info_plist = resources / "Bufer-Info.plist"
        self.tools = self.root / ".build/artifacts/sparkle/Sparkle/bin"
        self.tools.mkdir(parents=True)
        write_executable(self.tools / "sign_update", f'''#!/bin/zsh
[[ "$1" == --verify && "$3" == '{TEST_SIGNATURE}' && "$(<"$2")" == '{TEST_MESSAGE}' ]]
''')

    def stub_nested_test_runner(self, text="#!/usr/bin/env python3\n"):
        write_executable(self.scripts / "test-release-scripts.py", text)

    def run_script(self, name, *arguments, env=None, timeout=30):
        return subprocess.run(
            ["/bin/zsh", str(self.scripts / name), *map(str, arguments)],
            cwd=self.root, env=env, text=True, capture_output=True, timeout=timeout,
        )

    def run_codesign(self, *arguments):
        result = subprocess.run(
            ["codesign", *map(str, arguments)],
            text=True, capture_output=True, timeout=30,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def sign_framework(self, framework):
        xpc_dir = framework / "Versions/B/XPCServices"
        if xpc_dir.exists():
            for xpc in sorted(xpc_dir.glob("*.xpc")):
                self.run_codesign(
                    "--force", "--sign", "-", "--timestamp=none",
                    "--options", "runtime", xpc,
                )
        updater = framework / "Versions/B/Updater.app"
        if updater.exists():
            self.run_codesign(
                "--force", "--sign", "-", "--timestamp=none",
                "--options", "runtime", updater,
            )
        autoupdate = framework / "Versions/B/Autoupdate"
        if autoupdate.exists():
            self.run_codesign(
                "--force", "--sign", "-", "--timestamp=none",
                "--options", "runtime", autoupdate,
            )
        self.run_codesign("--force", "--sign", "-", "--timestamp=none", framework)

    def install_codesign_logging_shim(self, fake_bin):
        log_file = self.root / "codesign-calls.jsonl"
        write_executable(
            fake_bin / "codesign",
            f'''#!/usr/bin/env python3
import json
import sys

args = sys.argv[1:]
with open({str(log_file)!r}, "a") as handle:
    handle.write(json.dumps(args) + "\\n")
if "-dv" in args:
    sys.stderr.write("CodeDirectory v=20500 size=518 flags=0x10002(adhoc,runtime) hashes=5+7 location=embedded\\n")
sys.exit(0)
''',
        )
        return log_file

    def assert_codesign_sign_calls(
        self,
        log_file,
        expected_identity,
        expect_developer_id,
        expected_targets=None,
    ):
        calls = [json.loads(line) for line in log_file.read_text().splitlines()]
        sign_calls = [args for args in calls if "--sign" in args]
        verify_calls = [args for args in calls if "--verify" in args]
        self.assertEqual(len(sign_calls), 6)
        if expected_targets is not None:
            self.assertEqual(
                [Path(args[-1]).name for args in sign_calls],
                expected_targets,
            )
        for index, args in enumerate(sign_calls):
            self.assertNotIn("--deep", args)
            self.assertIn("--force", args)
            self.assertEqual(args[args.index("--sign") + 1], expected_identity)
            if expect_developer_id:
                self.assertIn("--timestamp", args)
                self.assertNotIn("--timestamp=none", args)
                self.assertIn("--options", args)
                self.assertEqual(args[args.index("--options") + 1], "runtime")
            else:
                self.assertIn("--timestamp=none", args)
                self.assertNotIn("--timestamp", args)
                if index < 4:
                    self.assertIn("--options", args)
                    self.assertEqual(args[args.index("--options") + 1], "runtime")
                else:
                    self.assertNotIn("--options", args)
        return verify_calls

    def assert_sparkle_helpers_require_runtime_and_presence(self, cases):
        for name, relative, missing_message in cases:
            with self.subTest(case=f"missing-{name}"):
                app = self.new_bundle(f"helper-missing-{name}")
                framework = app / "Contents/Frameworks/Sparkle.framework"
                target = app / relative
                if target.is_dir():
                    shutil.rmtree(target)
                else:
                    target.unlink()
                framework_link = framework / name
                if framework_link.is_symlink():
                    framework_link.unlink()
                self.sign_framework(framework)
                self.sign_app_only(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                self.assertIn(missing_message, result.stderr)
                self.assertIn(name, result.stderr)

            with self.subTest(case=f"no-runtime-{name}"):
                app = self.new_bundle(f"helper-no-runtime-{name}")
                framework = app / "Contents/Frameworks/Sparkle.framework"
                self.run_codesign("--force", "--sign", "-", "--timestamp=none", app / relative)
                self.run_codesign("--force", "--sign", "-", "--timestamp=none", framework)
                self.sign_app_only(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                self.assertIn("hardened runtime", result.stderr)
                self.assertIn(name, result.stderr)

    def sign_app_only(self, app):
        self.run_codesign("--force", "--sign", "-", "--timestamp=none", app)

    def sign(self, app):
        framework = app / "Contents/Frameworks/Sparkle.framework"
        if framework.exists():
            self.sign_framework(framework)
        self.sign_app_only(app)

    def new_bundle(self, name="Bufer"):
        app = self.root / "bundles" / f"{name}.app"
        app.parent.mkdir(parents=True, exist_ok=True)
        if app.exists():
            shutil.rmtree(app)
        shutil.copytree(self.signed_bundle_template(), app, symlinks=True)
        return app

    def signed_bundle_template(self):
        resources = self.info_plist.parent
        key = (self.info_plist.read_bytes(), *(
            (resources / f"{language}.lproj" / filename).read_bytes()
            for language, filename in LOCALIZATION_TABLES
        ))
        if key not in self.signed_bundle_templates:
            directory = Path(tempfile.mkdtemp(dir=shared_fixture_root()))
            self.signed_bundle_templates[key] = self.build_signed_bundle(directory / "Bufer.app")
        return self.signed_bundle_templates[key]

    def build_signed_bundle(self, app):
        contents = app / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Resources").mkdir()
        populate_sparkle_framework(contents / "Frameworks/Sparkle.framework")
        shutil.copy(self.stub_binaries["arm64"], contents / "MacOS/Bufer")
        values = plistlib.loads(self.info_plist.read_bytes())
        (contents / "Info.plist").write_bytes(plistlib.dumps(values))
        (contents / "Resources/Bufer.icns").write_bytes(b"fixture icon\n")
        for language, filename in LOCALIZATION_TABLES:
            table = Path(f"{language}.lproj") / filename
            (contents / "Resources" / table).parent.mkdir(exist_ok=True)
            shutil.copyfile(self.info_plist.parent / table, contents / "Resources" / table)
        self.sign(app)
        return app

    def run_static_smoke(self, app, env=None):
        run_env = dict(os.environ if env is None else env, BUFER_SMOKE_STATIC_ONLY="1")
        return self.run_script("smoke-test-app.sh", app, env=run_env)

    def update_info(self, app, **changes):
        info = app / "Contents/Info.plist"
        values = plistlib.loads(info.read_bytes())
        values.update(changes)
        info.write_bytes(plistlib.dumps(values))
        self.sign_app_only(app)

    def update_host_info(self, **changes):
        values = plistlib.loads(self.info_plist.read_bytes())
        values.update(changes)
        self.info_plist.write_bytes(plistlib.dumps(values))

    def init_temp_git_repo(self, commit=False):
        git = [
            "git", "-C", str(self.root),
            "-c", "user.name=t", "-c", "user.email=t@example.invalid",
        ]
        subprocess.run(git + ["init", "-q"], check=True)
        if commit:
            subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "t"], check=True)
        return git

    def run_extract(self):
        return subprocess.run(
            ["/bin/zsh", "-c", "source scripts/release-metadata.sh; extract_release_notes"],
            cwd=self.root, text=True, capture_output=True, timeout=20,
        )

    def assert_process_exits(self, pid, timeout, message):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            time.sleep(0.05)
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        self.fail(message)

    def appcast_xml(self, directory, signature=TEST_SIGNATURE):
        length = (directory / self.dmg_name).stat().st_size
        url = (
            f"{REPOSITORY_URL}/releases/download/v{HOST_VERSION}/"
            f"{self.dmg_name}"
        )
        return f'''<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Bufer</title>
    <link>{REPOSITORY_URL}</link>
    <sparkle:releaseNotesLink>{REPOSITORY_URL}/blob/main/CHANGELOG.md</sparkle:releaseNotesLink>
    <item>
      <title>Bufer {HOST_VERSION}</title>
      <sparkle:version>{HOST_VERSION}</sparkle:version>
      <sparkle:shortVersionString>{HOST_VERSION}</sparkle:shortVersionString>
      <enclosure url="{url}" length="{length}" type="application/octet-stream" sparkle:edSignature="{signature}" />
    </item>
  </channel>
</rss>
'''

    def write_checksums(self, directory, order=None):
        names = order or (self.dmg_name, "appcast.xml")
        paths = {
            self.dmg_name: directory / self.dmg_name,
            "appcast.xml": directory / "appcast.xml",
        }
        (directory / "SHA256SUMS").write_text("".join(
            hashlib.sha256(paths[name].read_bytes()).hexdigest() + "  " + name + "\n"
            for name in names
        ))

    def write_appcast(self, directory, xml):
        (directory / "appcast.xml").write_text(xml)
        self.write_checksums(directory)

    def make_artifacts(self, directory, signature=TEST_SIGNATURE):
        directory.mkdir(parents=True, exist_ok=True)
        (directory / self.dmg_name).write_text(TEST_MESSAGE)
        self.write_appcast(directory, self.appcast_xml(directory, signature=signature))

    def artifact_modes(self):
        local = self.root / "dist/release"
        downloaded = self.root / "downloaded release"
        self.make_artifacts(local)
        (local / "RELEASE_NOTES.md").write_text("Fixture notes\n")
        self.make_artifacts(downloaded)
        return (
            ("local", local, ()),
            ("downloaded", downloaded, (downloaded,)),
        )

    def assert_verification_fails_in_both_modes(self, mutate, reason):
        for mode, directory, arguments in self.artifact_modes():
            with self.subTest(mode=mode):
                mutate(directory)
                result = self.run_script("verify-release-artifacts.sh", *arguments)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(reason, result.stderr)

    def prepare_release_check_repo(self, swift_script="#!/bin/sh\nexit 0\n",
                                   write_changelog=True):
        self.init_temp_git_repo()
        if write_changelog:
            (self.root / "CHANGELOG.md").write_text(
                f"## {HOST_VERSION} — {RELEASE_DATE}\n\nFixture notes.\n"
            )
        fake_bin = self.root / "bin"
        fake_bin.mkdir(exist_ok=True)
        write_executable(fake_bin / "swift", swift_script)
        for name in (
            "package-app.sh", "smoke-test-app.sh", "build-release-artifacts.sh",
        ):
            write_executable(self.scripts / name, "#!/bin/sh\nexit 0\n")
        return fake_bin

    def prepare_guard_fixture(self):
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(
            swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n'
        )
        env = release_check_env(fake_bin, build_marker)
        return env, build_marker

    def test_secret_scan_reports_files_without_disclosing_matching_text(self):
        env, build_marker = self.prepare_guard_fixture()
        candidate = self.root / "candidate.txt"
        candidate.write_text("")
        subprocess.run(["git", "add", "candidate.txt"], cwd=self.root, check=True)
        for marker in (
            "sk-" + "A" * 24,
            "sk-proj-" + "A" * 24,
            "sk-ant-" + "B" * 24,
            "ghp_" + "B" * 24,
            "github_pat_" + "C" * 24,
            "-----BEGIN RSA " + "PRIVATE KEY-----",
        ):
            with self.subTest(prefix=marker[:3]):
                build_marker.unlink(missing_ok=True)
                candidate.write_text(marker + "\n")
                result = self.run_script("release-checks.sh", env=env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("candidate.txt", result.stderr)
                self.assertNotIn(marker, result.stdout + result.stderr)
                self.assertFalse(build_marker.exists())
        candidate.write_text("ordinary text\n")
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        build_marker.unlink()
        write_executable(
            self.root / "bin/git",
            "#!/bin/sh\necho 'untrusted scanner diagnostic' >&2\nexit 2\n",
        )
        result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("exit 2", result.stderr)
        self.assertNotIn("untrusted scanner diagnostic", result.stdout + result.stderr)
        self.assertFalse(build_marker.exists())

    def test_untracked_source_is_scanned_but_ignored_directories_pass(self):
        (self.root / ".gitignore").write_text(".build/\ndist/\n")
        env, build_marker = self.prepare_guard_fixture()
        (self.root / ".build").mkdir(exist_ok=True)
        (self.root / ".build/leak.txt").write_text("sk-" + "D" * 24 + "\n")
        (self.root / "dist").mkdir(exist_ok=True)
        (self.root / "dist/leak.txt").write_text("ghp_" + "E" * 24 + "\n")

        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        for path_text in (
            "Sources/Bufer/NewFile.swift",
            "docs/research/2026-12-15-new/notes.md",
        ):
            with self.subTest(path=path_text):
                path = self.root / path_text
                path.parent.mkdir(parents=True, exist_ok=True)
                marker = "sk-proj-" + "F" * 24
                path.write_text(marker + "\n")
                build_marker.unlink(missing_ok=True)
                result = self.run_script("release-checks.sh", env=env)
                path.unlink()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(path_text, result.stderr)
                self.assertNotIn(marker, result.stdout + result.stderr)
                self.assertFalse(build_marker.exists())

    def test_hygiene_scan_rejects_private_key_exports_and_local_paths_without_disclosure(self):
        env, build_marker = self.prepare_guard_fixture()
        key_32 = base64.b64encode(bytes(range(32))).decode()
        key_96 = base64.b64encode(bytes(range(96))).decode()
        local_user = "al" + "ice"
        local_path = f"/Users/{local_user}/Documents/notes.md"

        cases = (
            ("32-byte-key", key_32, "private-key-export", key_32),
            ("96-byte-key", key_96, "private-key-export", key_96),
            ("local-home-path", f"path = {local_path}", "local-home-path", local_user),
        )
        for tracked in (True, False):
            rel_path = "tracked-hygiene.txt" if tracked else "docs/untracked-hygiene.md"
            target = self.root / rel_path
            target.parent.mkdir(parents=True, exist_ok=True)
            if tracked:
                target.write_text("clean\n")
                subprocess.run(["git", "add", rel_path], cwd=self.root, check=True)
            for label, payload, category, secret_fragment in cases:
                with self.subTest(tracked=tracked, label=label):
                    build_marker.unlink(missing_ok=True)
                    target.write_text(f"header\n{payload}\n")
                    result = self.run_script("release-checks.sh", env=env)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(f"{rel_path}:2: {category}", result.stderr)
                    self.assertNotIn(secret_fragment, result.stdout + result.stderr)
                    self.assertFalse(build_marker.exists())
            if tracked:
                target.write_text("clean\n")
            else:
                target.unlink()

    def test_hygiene_scan_skips_gitignored_files_and_directories(self):
        (self.root / ".gitignore").write_text(".build/\ndist/\n*.local\n")
        env, build_marker = self.prepare_guard_fixture()
        (self.root / ".build").mkdir(exist_ok=True)
        (self.root / ".build/exported.key").write_text(
            base64.b64encode(bytes(range(32))).decode() + "\n"
        )
        (self.root / "dist").mkdir(exist_ok=True)
        (self.root / "dist/legacy.key").write_text(
            base64.b64encode(bytes(range(96))).decode() + "\n"
        )
        local_user = "al" + "ice"
        (self.root / "scratch.local").write_text(
            f"/Users/{local_user}/Documents/private.txt\n"
        )
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

    def test_hygiene_scan_allows_public_key_placeholders_and_synthetic_test_keys(self):
        env, build_marker = self.prepare_guard_fixture()
        swift_name_43 = "testSecondaryInstanceForwardsURLToPrimaryXX"
        self.assertEqual(len(swift_name_43), 43)
        swift_name_128 = "test" + "LongSwiftIdentifier" * 6 + "EndPadding"
        self.assertEqual(len(swift_name_128), 128)
        sample = self.root / "Tests/SampleTests.swift"
        sample.parent.mkdir(parents=True, exist_ok=True)
        sample.write_text(
            f'let publicKey = "{TEST_PUBLIC_KEY}"\n'
            'let examplePath = "/Users/example/Documents/projects/agent-skills"\n'
            'let placeholderPath = "/Users/<user>/Documents/notes.md"\n'
            f"func {swift_name_43}() {{}}\n"
            f"func {swift_name_128}() {{}}\n"
        )
        subprocess.run(["git", "add", "Tests/SampleTests.swift"], cwd=self.root, check=True)
        self.stub_nested_test_runner(
            "#!/usr/bin/env python3\n"
            f"# Synthetic test public key: {TEST_WRONG_PUBLIC_KEY}\n"
        )
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

    def test_release_checks_zero_network_guard_rejects_forbidden_apis(self):
        env, build_marker = self.prepare_guard_fixture()
        probe = self.root / "Sources/Bufer/NetworkLeak.swift"
        for token in (
            "LPMetadataProvider",
            "URLSession",
            "AsyncImage",
            "NWPathMonitor",
            "CFHTTPMessage",
            "CFReadStreamCreateForHTTPRequest",
            "CFSocket",
        ):
            with self.subTest(token=token):
                build_marker.unlink(missing_ok=True)
                probe.write_text(f"// forbidden token\nlet value = {token}()\n")
                result = self.run_script("release-checks.sh", env=env)
                probe.unlink()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Forbidden network API", result.stderr)
                self.assertIn(token, result.stderr)
                self.assertIn("Sources/Bufer/NetworkLeak.swift:2", result.stderr)
                self.assertFalse(build_marker.exists())

        fetcher = self.root / "Sources/Bufer/System/LinkMetadataFetcher.swift"
        original_fetcher = fetcher.read_text()
        for token in (
            "LPMetadataProvider",
            "AsyncImage",
            "NWPathMonitor",
            "CFHTTPMessage",
            "CFReadStreamCreateForHTTPRequest",
            "CFSocket",
        ):
            with self.subTest(fetcher_forbidden=token):
                build_marker.unlink(missing_ok=True)
                fetcher.write_text(original_fetcher + f"let leak = {token}()\n")
                result = self.run_script("release-checks.sh", env=env)
                fetcher.write_text(original_fetcher)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Forbidden network API", result.stderr)
                self.assertIn(token, result.stderr)
                self.assertFalse(build_marker.exists())

    def test_release_checks_clipboard_logging_guard_rejects_logging_calls(self):
        env, build_marker = self.prepare_guard_fixture()
        cases = (
            ("Sources/Bufer/System/ClipboardMonitor.swift", "print(", 'func leak() { print("fixture") }\n'),
            ("Sources/Bufer/System/PasteDispatcher.swift", "debugPrint(", 'func leak() { debugPrint("fixture") }\n'),
            ("Sources/Bufer/System/LinkMetadataFetcher.swift", "NSLog(", 'func leak() { NSLog("fixture") }\n'),
            ("Sources/Bufer/System/VisionImageExtractor.swift", "Logger(", 'func leak() { Logger("fixture") }\n'),
            ("Sources/BuferCore/HistoryStore.swift", "os_log(", 'func leak() { os_log("fixture") }\n'),
            ("Sources/Bufer/System/ClipboardMonitor.swift", "NSLogv(", 'func leak() { NSLogv("fixture", args) }\n'),
            ("Sources/Bufer/System/PasteDispatcher.swift", "CFShow(", "func leak() { CFShow(value) }\n"),
            ("Sources/Bufer/System/LinkMetadataFetcher.swift", "fputs(", 'func leak() { fputs("fixture", stderr) }\n'),
            ("Sources/Bufer/System/VisionImageExtractor.swift", "fwrite(", "func leak() { fwrite(ptr, 1, 1, stdout) }\n"),
            ("Sources/BuferCore/HistoryStore.swift", "puts(", 'func leak() { puts("fixture") }\n'),
            ("Sources/Bufer/System/ClipboardMonitor.swift", "dprintf(", 'func leak() { dprintf(1, "fixture") }\n'),
            ("Sources/Bufer/System/PasteDispatcher.swift", "fprintf(", 'func leak() { fprintf(stderr, "fixture") }\n'),
            ("Sources/Bufer/System/LinkMetadataFetcher.swift", "FileHandle.standardOutput", "let out = FileHandle.standardOutput\n"),
            ("Sources/Bufer/System/VisionImageExtractor.swift", "FileHandle.standardError", "let err = FileHandle.standardError\n"),
        )
        for relative, token, snippet in cases:
            path = self.root / relative
            original = path.read_text()
            with self.subTest(file=relative, token=token):
                build_marker.unlink(missing_ok=True)
                path.write_text(original + snippet)
                result = self.run_script("release-checks.sh", env=env)
                path.write_text(original)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Forbidden logging call", result.stderr)
                self.assertIn(relative, result.stderr)
                self.assertIn(token, result.stderr)
                self.assertFalse(build_marker.exists())

        benign = self.root / "Sources/Bufer/BenignNames.swift"
        with self.subTest(benign_identifiers=True):
            build_marker.unlink(missing_ok=True)
            benign.write_text(
                "func inputs() {}\n"
                "func outputs() {}\n"
                "func sprint() {}\n"
                "func CFShowStr() {}\n"
                "func my_fputs() {}\n"
                "func my_fprintf() {}\n"
                "let ok = FileHandle.standardOutputStream\n"
                "let ok2 = MyFileHandle.standardError\n"
            )
            result = self.run_script("release-checks.sh", env=env)
            benign.unlink()
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertTrue(build_marker.exists())

    def test_release_checks_logging_guard_covers_unlisted_sources_and_fails_closed(self):
        env, build_marker = self.prepare_guard_fixture()
        future = self.root / "Sources/Bufer/Future/NewlyExtracted.swift"
        future.parent.mkdir()
        outside = self.root / "outside.swift"
        outside.write_text('func leak() { print("fixture") }\n')

        def assert_rejected(message):
            result = self.run_script("release-checks.sh", env=env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(message, result.stderr)
            self.assertFalse(build_marker.exists())

        with self.subTest("file no list mentions"):
            future.write_text('// fixture\nfunc leak() { print("fixture") }\n')
            assert_rejected(
                "Forbidden logging call 'print(' in Sources/Bufer/Future/NewlyExtracted.swift:2"
            )
        with self.subTest("NUL byte does not hide a Swift file"):
            future.write_bytes(b'// \x00\nfunc leak() { print("fixture") }\n')
            assert_rejected("Forbidden logging call")
        with self.subTest("unreadable file"):
            future.write_text("// fixture\n")
            future.chmod(0)
            assert_rejected("NewlyExtracted.swift")
        future.unlink()
        with self.subTest("symlinked file"):
            future.symlink_to(outside)
            assert_rejected(
                "Sources must not contain symlinks: Sources/Bufer/Future/NewlyExtracted.swift"
            )
            future.unlink()
        with self.subTest("no Swift files"):
            for source in (self.root / "Sources").rglob("*.swift"):
                source.unlink()
            assert_rejected("Sources directory contains no Swift files")

    def test_release_checks_guards_only_runs_only_static_guards(self):
        repo_result = subprocess.run(
            ["/bin/zsh", str(REPOSITORY / "scripts/release-checks.sh"), "--guards-only"],
            cwd=REPOSITORY, text=True, capture_output=True, timeout=30,
        )
        self.assertEqual(
            repo_result.returncode, 0, repo_result.stdout + repo_result.stderr
        )
        self.assertIn("All static repository guards passed", repo_result.stdout)

        git = self.init_temp_git_repo(commit=True)
        subprocess.run(git + ["tag", f"v{HOST_VERSION}"], check=True)
        build_marker = self.root / "downstream-ran"
        fail_if_run = '#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 99\n'
        fake_bin = self.prepare_release_check_repo(
            swift_script=fail_if_run, write_changelog=False,
        )
        for name in (
            "test-release-scripts.py",
            "package-app.sh",
            "smoke-test-app.sh",
            "build-release-artifacts.sh",
        ):
            write_executable(self.scripts / name, fail_if_run)
        env = release_check_env(fake_bin, build_marker)

        result = self.run_script("release-checks.sh", "--guards-only", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("All static repository guards passed", result.stdout)
        self.assertFalse(build_marker.exists())

        full_result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(full_result.returncode, 0)
        self.assertIn("already exists", full_result.stderr)
        self.assertFalse(build_marker.exists())

        monitor = self.root / "Sources/Bufer/System/ClipboardMonitor.swift"
        original_monitor = monitor.read_text()
        with self.subTest("rejects print("):
            monitor.write_text(original_monitor + 'func leak() { print("fixture") }\n')
            bad = self.run_script("release-checks.sh", "--guards-only", env=env)
            monitor.write_text(original_monitor)
            self.assertNotEqual(bad.returncode, 0)
            self.assertIn("Forbidden logging call", bad.stderr)
            self.assertIn("print(", bad.stderr)
            self.assertFalse(build_marker.exists())

    def test_release_checks_rejects_unknown_flags(self):
        env, build_marker = self.prepare_guard_fixture()
        for args in (
            ("--unknown-flag",),
            ("--guards-only", "--unknown-flag"),
            ("unexpected",),
        ):
            with self.subTest(args=args):
                build_marker.unlink(missing_ok=True)
                result = self.run_script("release-checks.sh", *args, env=env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Unknown option:", result.stderr)
                self.assertIn("Usage:", result.stderr)
                self.assertFalse(build_marker.exists())

    def test_release_script_test_failure_blocks_continuation(self):
        env, build_marker = self.prepare_guard_fixture()
        write_executable(
            self.scripts / "test-release-scripts.py",
            "#!/usr/bin/env python3\nimport sys\nsys.exit(7)\n",
        )
        result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(build_marker.exists())

    def test_release_script_regression_stage_runs_once(self):
        fake_bin = self.prepare_release_check_repo()
        counter = self.root / "release-tests-runs.txt"
        (self.scripts / "test-release-scripts.py").write_text(
            "#!/usr/bin/env python3\n"
            "from pathlib import Path\n"
            f"counter = Path({str(counter)!r})\n"
            "with counter.open('a') as stream:\n"
            "    stream.write('run\\n')\n"
        )
        result = self.run_script("release-checks.sh", env=env_with_path(fake_bin))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(counter.read_text().splitlines(), ["run"])

    def test_release_checks_forces_full_smoke_test_even_when_static_only_is_inherited(self):
        fake_bin = self.prepare_release_check_repo()
        smoke_env_log = self.root / "smoke-static-only.txt"
        artifacts_marker = self.root / "artifacts-ran"
        write_executable(
            self.scripts / "smoke-test-app.sh",
            "#!/bin/sh\n"
            "printf '%s\\n' \"${BUFER_SMOKE_STATIC_ONLY-<unset>}\" > \"$SMOKE_ENV_LOG\"\n"
            "if [ \"${SMOKE_SHOULD_FAIL:-0}\" = \"1\" ]; then\n"
            "  echo 'full smoke test failed' >&2\n"
            "  exit 1\n"
            "fi\n"
            "exit 0\n",
        )
        write_executable(
            self.scripts / "build-release-artifacts.sh",
            "#!/bin/sh\ntouch \"$ARTIFACTS_MARKER\"\nexit 0\n",
        )
        env = env_with_path(
            fake_bin,
            BUFER_SMOKE_STATIC_ONLY="1",
            SMOKE_ENV_LOG=str(smoke_env_log),
            ARTIFACTS_MARKER=str(artifacts_marker),
        )
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(smoke_env_log.read_text().strip(), "0")
        self.assertTrue(artifacts_marker.exists())

        smoke_env_log.unlink()
        artifacts_marker.unlink()
        failing = self.run_script("release-checks.sh", env=dict(env, SMOKE_SHOULD_FAIL="1"))
        self.assertNotEqual(failing.returncode, 0)
        self.assertEqual(smoke_env_log.read_text().strip(), "0")
        self.assertIn("full smoke test failed", failing.stderr)
        self.assertFalse(artifacts_marker.exists())

    def check_version(self, short, canonical, heading):
        self.update_host_info(CFBundleShortVersionString=short, CFBundleVersion=canonical)
        (self.root / "CHANGELOG.md").write_text(heading + "\n\nFixture notes.\n")
        return self.run_release_checks()

    def run_release_checks(self):
        fake_bin = self.prepare_release_check_repo(write_changelog=False)
        return self.run_script("release-checks.sh", env=env_with_path(fake_bin))

    def test_calendar_version_is_accepted_only_when_fields_and_changelog_agree(self):
        for version, date in (("26.11.22.1", "2026-11-22"), ("27.1.5.12", "2027-01-05")):
            with self.subTest(version=version):
                result = self.check_version(version, version, f"## {version} — {date}")
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for short, canonical, date, message in (
            ("1.6", "1.6.0", "2026-11-22", "YY.M.D.N"),
            ("26.01.5.1", "26.01.5.1", "2026-01-05", "YY.M.D.N"),
            ("26.11.22.0", "26.11.22.0", "2026-11-22", "YY.M.D.N"),
            ("26.2.30.1", "26.2.30.1", "2026-02-30", "valid date"),
            ("26.11.22", "26.11.22.1", "2026-11-22", "disagree"),
            ("26.11.22.1", "26.11.22.1", "2026-11-21", "CHANGELOG.md"),
        ):
            with self.subTest(short=short, canonical=canonical, date=date):
                result = self.check_version(short, canonical, f"## {canonical} — {date}")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_release_checks_rejects_invalid_changelog_sections(self):
        (self.root / "CHANGELOG.md").write_text("## 26.11.21.1 — 2026-11-21\n\nOlder.\n")
        result = self.run_release_checks()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("CHANGELOG.md has no section", result.stderr)

    def test_extract_release_notes_requires_substantive_content_and_preserves_formatting(self):
        heading = f"## {HOST_VERSION} — {RELEASE_DATE}"
        rejected = (
            ("lookalike", "## 26x12x19x1 — 2026-12-19\n\nFixture notes.\n", "has no section"),
            ("duplicate", f"{heading}\n\nFirst.\n\n{heading}\n\nSecond.\n", "duplicate"),
            ("missing", "## 26.11.21.1 — 2026-11-21\n\nOlder.\n", "has no section"),
            (
                "wrong date",
                f"## {HOST_VERSION} — 2026-12-18\n\nWrong date notes.\n",
                f"has no section '{heading}'",
            ),
            ("empty", f"{heading}\n\n## 26.11.21.1 — 2026-11-21\n\nOlder.\n", "empty"),
            (
                "empty-subheadings",
                f"{heading}\n\n"
                "### Added\n\n### Changed\n\n#### Sub\n\n### Removed\n\n"
                "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n",
                "empty",
            ),
            (
                "single-line-comment",
                f"{heading}\n\n"
                "<!-- release notes TBD -->\n\n"
                "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n",
                "empty",
            ),
            (
                "multiline-comment",
                f"{heading}\n\n"
                "<!--\n- Hidden bullet\n### Hidden heading\n-->\n\n"
                "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n",
                "empty",
            ),
            (
                "subheadings-and-comments",
                f"{heading}\n\n"
                "<!-- top comment -->\n"
                "### Главное <!-- inline comment -->\n\n"
                "<!--\n- Commented out item\n-->\n\n"
                "### Установка и обновление\n\n"
                "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n",
                "empty",
            ),
        )
        for name, changelog, message in rejected:
            with self.subTest(rejected=name):
                (self.root / "CHANGELOG.md").write_text(changelog)
                result = self.run_extract()
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, "")
                self.assertIn(message, result.stderr)

        expected_body = (
            "\n"
            "### Главное\n"
            "\n"
            "<!-- internal note -->\n"
            "- First item with `code`.\n"
            "  - Indented detail.\n"
            "\n"
            "### Fixed"
        )
        (self.root / "CHANGELOG.md").write_text(
            "## Unreleased\n\n- Unreleased item.\n\n"
            f"{heading}\n{expected_body}\n\n"
            "## 26.11.21.1 — 2026-11-21\n\n- Older note.\n"
        )
        result = self.run_extract()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout, expected_body + "\n")
        self.assertNotIn("Unreleased", result.stdout)
        self.assertNotIn("Older note.", result.stdout)

        trailing_body = "\n<!--\ncomment\n--> - Added after comment."
        (self.root / "CHANGELOG.md").write_text(
            f"{heading}\n{trailing_body}\n"
        )
        result = self.run_extract()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout, trailing_body + "\n")

    def test_extract_release_notes_handles_crlf_changelog(self):
        heading = f"## {HOST_VERSION} — {RELEASE_DATE}"
        crlf_changelog = (
            f"## Unreleased\r\n\r\n- Draft.\r\n\r\n"
            f"{heading}\r\n\r\n### Главное\r\n\r\n- CRLF note.\r\n\r\n"
            f"## 26.11.21.1 — 2026-11-21\r\n\r\n- Older.\r\n"
        )
        (self.root / "CHANGELOG.md").write_bytes(crlf_changelog.encode("utf-8"))
        result = self.run_extract()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("\r", result.stdout)
        self.assertIn("- CRLF note.", result.stdout)
        self.assertNotIn("Draft.", result.stdout)
        self.assertNotIn("Older.", result.stdout)

        empty_crlf = f"{heading}\r\n\r\n### Главное\r\n\r\n## 26.11.21.1 — 2026-11-21\r\n\r\n- Older.\r\n"
        (self.root / "CHANGELOG.md").write_bytes(empty_crlf.encode("utf-8"))
        rejected = self.run_extract()
        self.assertNotEqual(rejected.returncode, 0)
        self.assertIn("empty", rejected.stderr)

    def test_release_metadata_rejects_missing_info_plist(self):
        self.info_plist.unlink()
        result = subprocess.run(
            ["/bin/zsh", "-c", "source scripts/release-metadata.sh"],
            cwd=self.root, text=True, capture_output=True, timeout=10,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Host Info.plist is missing", result.stderr)

    def test_next_version_continues_todays_sequence(self):
        git = self.init_temp_git_repo(commit=True)
        fake_bin = self.root / "bin"
        fake_bin.mkdir()
        write_executable(
            fake_bin / "date", '#!/bin/sh\n[ "$TZ" = UTC ] && echo 26.12.19\n'
        )
        env = env_with_path(fake_bin)

        def next_version():
            result = self.run_script("next-version.sh", env=env)
            self.assertEqual(result.returncode, 0, result.stderr)
            return result.stdout.strip()

        self.assertEqual(next_version(), "26.12.19.1")
        for tag in ("v1.5.0", "release-99", "v99.2.30.1", "99.12.31.1", "v26.12.18.4"):
            subprocess.run(git + ["tag", tag], check=True)
        self.assertEqual(next_version(), "26.12.19.1")
        subprocess.run(git + ["tag", "v26.12.19.9"], check=True)
        self.assertEqual(next_version(), "26.12.19.10")
        subprocess.run(git + ["tag", "v26.12.19.10"], check=True)
        self.assertEqual(next_version(), "26.12.19.11")
        subprocess.run(git + ["tag", "v26.12.20.7"], check=True)
        rejected = self.run_script("next-version.sh", env=env)
        self.assertNotEqual(rejected.returncode, 0)
        self.assertEqual(rejected.stdout.strip(), "")
        self.assertIn("v26.12.20.7", rejected.stderr)

    def test_release_version_must_strictly_increase_against_git_tags(self):
        git = self.init_temp_git_repo(commit=True)
        build_marker = self.root / "build-ran"
        fake_bin = self.prepare_release_check_repo(
            swift_script='#!/bin/sh\ntouch "$BUILD_MARKER"\nexit 0\n',
            write_changelog=False,
        )
        env = release_check_env(fake_bin, build_marker)

        def set_version(version, date):
            self.update_host_info(CFBundleShortVersionString=version, CFBundleVersion=version)
            (self.root / "CHANGELOG.md").write_text(
                f"## {version} — {date}\n\nFixture notes.\n"
            )

        set_version("26.12.18.9", "2026-12-18")
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        for tag in ("v1.5.0", "release-99", "v99.2.30.1", "v99.13.1.1", "99.12.31.1", "v26.12.18.8"):
            subprocess.run(git + ["tag", tag], check=True)
        build_marker.unlink()
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        subprocess.run(git + ["tag", "v26.12.18.9"], check=True)
        build_marker.unlink()
        result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("v26.12.18.9", result.stderr)
        self.assertIn("already exists", result.stderr)
        self.assertFalse(build_marker.exists())

        set_version("26.12.18.10", "2026-12-18")
        result = self.run_script("release-checks.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(build_marker.exists())

        subprocess.run(git + ["tag", "-d", "v26.12.18.9"], check=True, capture_output=True)
        subprocess.run(git + ["tag", "v26.12.18.10"], check=True)
        set_version("26.12.18.9", "2026-12-18")
        build_marker.unlink()
        result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("v26.12.18.10", result.stderr)
        self.assertIn("strictly greater", result.stderr)
        self.assertFalse(build_marker.exists())

        subprocess.run(git + ["tag", "v27.1.1.1"], check=True)
        set_version("26.12.18.11", "2026-12-18")
        result = self.run_script("release-checks.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("v27.1.1.1", result.stderr)
        self.assertIn("strictly greater", result.stderr)
        self.assertFalse(build_marker.exists())

    def test_build_release_artifacts_blocks_non_increasing_version_before_touching_artifacts(self):
        git = self.init_temp_git_repo(commit=True)
        write_executable(
            self.tools / "generate_appcast", "#!/bin/sh\necho unexpected >&2\nexit 99\n"
        )
        write_executable(
            self.scripts / "make-dmg.sh", "#!/bin/sh\necho unexpected >&2\nexit 99\n"
        )
        write_executable(
            self.scripts / "verify-release-artifacts.sh", "#!/bin/sh\nexit 0\n"
        )
        (self.root / "CHANGELOG.md").write_text(
            f"## {HOST_VERSION} — {RELEASE_DATE}\n\nFixture notes.\n"
        )
        artifacts = self.root / "dist/release"
        artifacts.mkdir(parents=True)
        sentinel = artifacts / "sentinel.txt"
        sentinel.write_text("keep me\n")
        for label, tag, expected_message in (
            ("equal", f"v{HOST_VERSION}", "already exists"),
            ("higher", "v26.12.19.2", "strictly greater"),
        ):
            with self.subTest(case=label):
                subprocess.run(git + ["tag", tag], check=True)
                result = self.run_script("build-release-artifacts.sh")
                subprocess.run(git + ["tag", "-d", tag], check=True, capture_output=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(expected_message, result.stderr)
                self.assertEqual(sentinel.read_text(), "keep me\n")
                self.assertEqual(
                    sorted(path.name for path in artifacts.iterdir()), ["sentinel.txt"]
                )

    def test_already_tagged_release_still_allows_artifact_and_metadata_verification(self):
        git = self.init_temp_git_repo(commit=True)
        subprocess.run(git + ["tag", f"v{HOST_VERSION}"], check=True)
        (self.root / "CHANGELOG.md").write_text(
            f"## {HOST_VERSION} — {RELEASE_DATE}\n\nFixture notes.\n"
        )
        metadata_check = subprocess.run(
            [
                "/bin/zsh", "-c",
                "source scripts/release-metadata.sh; "
                "require_calendar_version; require_matching_host_version; "
                "extract_release_notes >/dev/null",
            ],
            cwd=self.root, text=True, capture_output=True, timeout=20,
        )
        self.assertEqual(metadata_check.returncode, 0, metadata_check.stdout + metadata_check.stderr)
        for mode, _, arguments in self.artifact_modes():
            with self.subTest(mode=mode):
                result = self.run_script("verify-release-artifacts.sh", *arguments)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_build_release_artifacts_rejects_bad_changelog_before_touching_artifacts(self):
        self.init_temp_git_repo()
        write_executable(self.tools / "generate_appcast", '''#!/bin/zsh
print '<appcast/>' > "${@: -1}/appcast.xml"
''')
        write_executable(self.scripts / "make-dmg.sh", '''#!/bin/zsh
source "${0:A:h}/release-metadata.sh"
print -r -- fixture-disk-image > "$dmg_path"
''')
        write_executable(
            self.scripts / "verify-release-artifacts.sh", "#!/bin/sh\nexit 0\n"
        )
        artifacts = self.root / "dist/release"

        (self.root / "CHANGELOG.md").write_text(
            "## Unreleased\n\nUnreleased notes.\n\n"
            f"## {HOST_VERSION} — {RELEASE_DATE}\n\nFixture release notes.\n\n"
            "## 26.11.21.1 — 2026-11-21\n\nOlder notes.\n"
        )
        result = self.run_script("build-release-artifacts.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        notes = (artifacts / "RELEASE_NOTES.md").read_text()
        self.assertIn("Fixture release notes.", notes)
        self.assertNotIn("Older notes.", notes)
        self.assertNotIn("Unreleased", notes)

        shutil.rmtree(artifacts)
        artifacts.mkdir()
        sentinel = artifacts / "sentinel.txt"
        sentinel.write_text("keep me\n")
        (self.root / "CHANGELOG.md").write_text(
            f"## {HOST_VERSION} — {RELEASE_DATE}\n\n"
            "## 26.11.21.1 — 2026-11-21\n\nOlder notes.\n"
        )
        result = self.run_script("build-release-artifacts.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("empty", result.stderr)
        self.assertEqual(sentinel.read_text(), "keep me\n")
        self.assertEqual([path.name for path in artifacts.iterdir()], ["sentinel.txt"])

    def snapshot_directory_hashes(self, directory):
        return {
            str(path.relative_to(directory)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted(directory.rglob("*"))
            if path.is_file()
        }

    def install_dist_app(self):
        app = self.new_bundle("dist-source")
        dist_app = self.root / "dist/Bufer.app"
        dist_app.parent.mkdir(parents=True, exist_ok=True)
        if dist_app.exists():
            shutil.rmtree(dist_app)
        shutil.copytree(app, dist_app, symlinks=True)
        return dist_app

    def make_previous_release_set(self):
        artifacts = self.root / "dist/release"
        if artifacts.exists():
            shutil.rmtree(artifacts)
        artifacts.mkdir(parents=True)
        (artifacts / "Bufer-26.12.18.1.dmg").write_text("previous-dmg-payload")
        (artifacts / "appcast.xml").write_text("<rss>previous-appcast</rss>\n")
        (artifacts / "SHA256SUMS").write_text("0" * 64 + "  Bufer-26.12.18.1.dmg\n")
        (artifacts / "RELEASE_NOTES.md").write_text("Previous release notes.\n")
        return artifacts, self.snapshot_directory_hashes(artifacts)

    def prepare_staged_build_stubs(self, hdiutil_marker=None):
        (self.root / "CHANGELOG.md").write_text(
            f"## {HOST_VERSION} — {RELEASE_DATE}\n\nNew staged release notes.\n"
        )
        fake_bin = self.root / "fake-bin"
        fake_bin.mkdir(exist_ok=True)
        marker_line = f'touch "{hdiutil_marker}"\n' if hdiutil_marker else ""
        write_executable(
            fake_bin / "hdiutil",
            f'''#!/bin/zsh
{FAKE_HDIUTIL_QUIET}{marker_line}if [[ "$1" == "create" ]]; then
  printf '%s' '{TEST_MESSAGE}' > "${{@: -1}}"
  exit 0
fi
if [[ "$1" == "verify" ]]; then
  [[ -f "${{@: -1}}" ]]
  exit $?
fi
exit 1
''',
        )
        write_executable(
            self.tools / "generate_appcast",
            f'''#!/bin/zsh
target="${{@: -1}}"
dmg="$target/{self.dmg_name}"
length=$(stat -f%z "$dmg")
cat > "$target/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Bufer</title>
    <link>{REPOSITORY_URL}</link>
    <sparkle:releaseNotesLink>{REPOSITORY_URL}/blob/main/CHANGELOG.md</sparkle:releaseNotesLink>
    <item>
      <title>Bufer {HOST_VERSION}</title>
      <sparkle:version>{HOST_VERSION}</sparkle:version>
      <sparkle:shortVersionString>{HOST_VERSION}</sparkle:shortVersionString>
      <enclosure url="{REPOSITORY_URL}/releases/download/v{HOST_VERSION}/{self.dmg_name}" length="$length" type="application/octet-stream" sparkle:edSignature="{TEST_SIGNATURE}" />
    </item>
  </channel>
</rss>
EOF
''',
        )
        return fake_bin

    def assert_no_staging_leftovers(self, directory=None):
        directory = directory or self.root / "dist"
        if not directory.exists():
            return
        leftovers = [
            entry.name for entry in directory.iterdir()
            if entry.name.startswith((
                ".release-staging.", ".release-backup.",
                ".package-staging.", ".package-backup.",
            ))
        ]
        self.assertEqual(leftovers, [])

    def test_build_release_artifacts_atomic_staging_preserves_previous_on_every_failure(self):
        self.init_temp_git_repo()
        self.install_dist_app()
        fake_bin = self.prepare_staged_build_stubs()
        base_env = env_with_path(fake_bin)

        with self.subTest("missing sign_update"):
            artifacts, before = self.make_previous_release_set()
            sign_update_backup = (self.tools / "sign_update").read_text()
            (self.tools / "sign_update").unlink()
            result = self.run_script("build-release-artifacts.sh", env=base_env)
            write_executable(self.tools / "sign_update", sign_update_backup)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("sign_update", result.stderr)
            self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
            self.assert_no_staging_leftovers()

        with self.subTest("missing hdiutil"):
            artifacts, before = self.make_previous_release_set()
            minimal_bin = self.root / "minimal-bin"
            minimal_bin.mkdir()
            for tool in ("git", "shasum", "ditto", "mktemp", "install", "rm", "mv", "awk", "date", "python3"):
                resolved = shutil.which(tool)
                if resolved:
                    os.symlink(resolved, minimal_bin / tool)
            result = self.run_script(
                "build-release-artifacts.sh",
                env=dict(os.environ, PATH=str(minimal_bin)),
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("hdiutil", result.stderr)
            self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
            self.assert_no_staging_leftovers()

        with self.subTest("stale dist/Bufer.app version"):
            artifacts, before = self.make_previous_release_set()
            dist_app = self.install_dist_app()
            self.update_info(
                dist_app,
                CFBundleShortVersionString="26.12.18.1",
                CFBundleVersion="26.12.18.1",
            )
            result = self.run_script("build-release-artifacts.sh", env=base_env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("26.12.18.1", result.stderr)
            self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
            self.assert_no_staging_leftovers()
            self.install_dist_app()

        with self.subTest("hdiutil failure"):
            artifacts, before = self.make_previous_release_set()
            hdiutil_backup = (fake_bin / "hdiutil").read_text()
            write_executable(fake_bin / "hdiutil", "#!/bin/sh\nexit 1\n")
            result = self.run_script("build-release-artifacts.sh", env=base_env)
            write_executable(fake_bin / "hdiutil", hdiutil_backup)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
            self.assert_no_staging_leftovers()

        with self.subTest("generate_appcast produces no appcast.xml"):
            artifacts, before = self.make_previous_release_set()
            appcast_backup = (self.tools / "generate_appcast").read_text()
            write_executable(self.tools / "generate_appcast", "#!/bin/sh\nexit 0\n")
            result = self.run_script("build-release-artifacts.sh", env=base_env)
            write_executable(self.tools / "generate_appcast", appcast_backup)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("appcast.xml", result.stderr)
            self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
            self.assert_no_staging_leftovers()

        with self.subTest("verification failure with bad public key"):
            artifacts, before = self.make_previous_release_set()
            original_plist = self.info_plist.read_bytes()
            self.update_host_info(SUPublicEDKey=TEST_WRONG_PUBLIC_KEY)
            self.update_info(self.root / "dist/Bufer.app", SUPublicEDKey=TEST_WRONG_PUBLIC_KEY)
            result = self.run_script("build-release-artifacts.sh", env=base_env)
            self.info_plist.write_bytes(original_plist)
            self.install_dist_app()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("SUPublicEDKey", result.stderr)
            self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
            self.assert_no_staging_leftovers()

        with self.subTest("swap failure restores previous release directory"):
            artifacts, before = self.make_previous_release_set()
            swap_bin = self.root / "swap-fail-bin"
            swap_bin.mkdir()
            write_executable(
                swap_bin / "mv",
                '''#!/bin/zsh
if [[ "$1" == *".release-staging."* && "$2" == *"/dist/release" ]]; then
  exit 1
fi
exec /bin/mv "$@"
''',
            )
            swap_env = env_with_path(swap_bin, fake_bin)
            result = self.run_script("build-release-artifacts.sh", env=swap_env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("restored previous artifacts", result.stderr)
            self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
            self.assert_no_staging_leftovers()

        with self.subTest("success produces complete 4-artifact set"):
            artifacts, before = self.make_previous_release_set()
            result = self.run_script("build-release-artifacts.sh", env=base_env)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(
                sorted(path.name for path in artifacts.iterdir()),
                sorted([self.dmg_name, "appcast.xml", "SHA256SUMS", "RELEASE_NOTES.md"]),
            )
            self.assertIn("New staged release notes.", (artifacts / "RELEASE_NOTES.md").read_text())
            self.assertNotEqual(self.snapshot_directory_hashes(artifacts), before)
            self.assert_no_staging_leftovers()

    def test_build_release_artifacts_rejects_app_without_release_certificate(self):
        self.init_temp_git_repo()
        self.install_dist_app()
        fake_bin = self.prepare_staged_build_stubs()
        shutil.copy2(
            REPOSITORY / "scripts/release-metadata.sh", self.scripts / "release-metadata.sh"
        )
        artifacts, before = self.make_previous_release_set()
        result = self.run_script("build-release-artifacts.sh", env=env_with_path(fake_bin))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not signed with the Bufer Release certificate", result.stderr)
        self.assertEqual(self.snapshot_directory_hashes(artifacts), before)
        self.assert_no_staging_leftovers()

    def test_build_release_artifacts_uses_custom_release_and_sparkle_tool_dirs(self):
        self.init_temp_git_repo()
        self.install_dist_app()
        fake_bin = self.prepare_staged_build_stubs()
        alternate_tools = self.root / "alternate-sparkle-tools"
        alternate_tools.mkdir()
        for name in ("generate_appcast", "sign_update"):
            shutil.copy2(self.tools / name, alternate_tools / name)
            (alternate_tools / name).chmod(0o755)
        custom_release = self.root / "custom-release"
        env = env_with_path(
            fake_bin,
            BUFER_RELEASE_DIR=str(custom_release),
            BUFER_SPARKLE_TOOLS_DIR=str(alternate_tools),
        )
        result = self.run_script("build-release-artifacts.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(
            sorted(path.name for path in custom_release.iterdir()),
            sorted([self.dmg_name, "appcast.xml", "SHA256SUMS", "RELEASE_NOTES.md"]),
        )
        self.assertFalse((self.root / "dist/release").exists())

    def test_build_release_artifacts_refuses_unsafe_release_dir_targets(self):
        self.init_temp_git_repo()
        self.install_dist_app()
        fake_bin = self.prepare_staged_build_stubs()
        base_env = env_with_path(fake_bin)

        release = self.root / "dist/release"
        release.mkdir(parents=True)
        sentinel = release / "unrelated.txt"
        sentinel.write_text("keep me\n")
        result = self.run_script("build-release-artifacts.sh", env=base_env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unrelated entry", result.stderr)
        self.assertEqual(sentinel.read_text(), "keep me\n")
        self.assertEqual(sorted(path.name for path in release.iterdir()), ["unrelated.txt"])
        self.assert_no_staging_leftovers()

        dir_named_like_artifact = self.root / "dist/dir-artifact-release"
        fake_dmg_dir = dir_named_like_artifact / "Bufer-backup.dmg"
        fake_dmg_dir.mkdir(parents=True)
        nested_file = fake_dmg_dir / "precious.txt"
        nested_file.write_text("do not delete\n")
        result = self.run_script(
            "build-release-artifacts.sh",
            env=dict(base_env, BUFER_RELEASE_DIR=str(dir_named_like_artifact)),
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("non-file entry", result.stderr)
        self.assertEqual(nested_file.read_text(), "do not delete\n")
        self.assert_no_staging_leftovers()

        victim = self.root / "victim-dir"
        victim.mkdir()
        victim_sentinel = victim / "victim.txt"
        victim_sentinel.write_text("victim data\n")
        symlink_release = self.root / "dist/symlink-release"
        symlink_release.symlink_to(victim)
        result = self.run_script(
            "build-release-artifacts.sh",
            env=dict(base_env, BUFER_RELEASE_DIR=str(symlink_release)),
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("symlinked release directory", result.stderr)
        self.assertTrue(symlink_release.is_symlink())
        self.assertEqual(victim_sentinel.read_text(), "victim data\n")
        self.assertFalse((victim / self.dmg_name).exists())
        self.assert_no_staging_leftovers()

        repo_root = self.root.resolve()
        before_entries = sorted(path.name for path in repo_root.iterdir())
        result = self.run_script(
            "build-release-artifacts.sh",
            env=dict(base_env, BUFER_RELEASE_DIR=str(repo_root)),
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("protected directory", result.stderr)
        self.assertEqual(
            sorted(path.name for path in repo_root.iterdir()), before_entries
        )
        self.assertTrue((repo_root / "CHANGELOG.md").exists())
        self.assert_no_staging_leftovers()

    def test_make_dmg_rejects_stale_and_broken_app_before_creating_dmg(self):
        hdiutil_marker = self.root / "hdiutil-ran"
        fake_bin = self.prepare_staged_build_stubs(hdiutil_marker=hdiutil_marker)
        env = env_with_path(fake_bin)
        result = self.run_script("make-dmg.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Application bundle is missing", result.stderr)
        self.assertFalse(hdiutil_marker.exists())

        dist_app = self.install_dist_app()
        self.update_info(
            dist_app,
            CFBundleShortVersionString="26.12.18.1",
            CFBundleVersion="26.12.18.1",
        )
        result = self.run_script("make-dmg.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("26.12.18.1", result.stderr)
        self.assertFalse(hdiutil_marker.exists())

        dist_app = self.install_dist_app()
        extra = dist_app / "Contents/Resources/Unexpected.txt"
        extra.write_text("stale\n")
        self.sign_app_only(dist_app)
        result = self.run_script("make-dmg.sh", env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Host Contents/Resources", result.stderr)
        self.assertFalse(hdiutil_marker.exists())

        self.install_dist_app()
        result = self.run_script("make-dmg.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(hdiutil_marker.exists())
        self.assertEqual(
            (self.root / "dist/release" / self.dmg_name).read_text(), TEST_MESSAGE
        )

    def test_make_dmg_refuses_symlinked_dmg_and_retries_transient_resource_busy(self):
        self.install_dist_app()
        hdiutil_marker = self.root / "hdiutil-ran"
        fake_bin = self.prepare_staged_build_stubs(hdiutil_marker=hdiutil_marker)
        env = env_with_path(fake_bin)

        with self.subTest("symlinked dmg path"):
            release_dir = self.root / "dist/release"
            release_dir.mkdir(parents=True, exist_ok=True)
            victim = self.root / "victim.dmg"
            victim.write_text("victim-contents\n")
            symlink_dmg = release_dir / self.dmg_name
            symlink_dmg.symlink_to(victim)
            result = self.run_script("make-dmg.sh", env=env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("symlinked disk image", result.stderr)
            self.assertFalse(hdiutil_marker.exists())
            self.assertTrue(symlink_dmg.is_symlink())
            self.assertEqual(victim.read_text(), "victim-contents\n")
            symlink_dmg.unlink()

        with self.subTest("symlinked release dir"):
            victim_dir = self.root / "victim-release-dir"
            victim_dir.mkdir()
            symlink_dir = self.root / "symlink-release-dir"
            symlink_dir.symlink_to(victim_dir)
            for candidate in (
                str(symlink_dir),
                str(symlink_dir) + "/",
                str(symlink_dir) + "///",
            ):
                result = self.run_script(
                    "make-dmg.sh",
                    env=dict(env, BUFER_RELEASE_DIR=candidate),
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("symlinked release directory", result.stderr)
                self.assertFalse(hdiutil_marker.exists())

        with self.subTest("transient resource busy succeeds on retry"):
            attempts_file = self.root / "hdiutil-attempts.txt"
            retry_bin = self.root / "retry-hdiutil-bin"
            retry_bin.mkdir()
            write_executable(
                retry_bin / "hdiutil",
                f'''#!/bin/zsh
{FAKE_HDIUTIL_QUIET}if [[ "$1" == "create" ]]; then
  count=0
  [[ -f "{attempts_file}" ]] && count=$(<"{attempts_file}")
  count=$(( count + 1 ))
  print -r -- "$count" > "{attempts_file}"
  if (( count < 3 )); then
    print -r -- "partial" > "${{@: -1}}"
    # hdiutil localizes the message by system language; only -verbose adds errno.
    (( ${{@[(Ie)-verbose]}} )) && print -u2 "hdiutil: create: returning 16"
    print -u2 "hdiutil: create failed - Ресурс занят"
    exit 1
  fi
  printf '%s' '{TEST_MESSAGE}' > "${{@: -1}}"
  exit 0
fi
if [[ "$1" == "verify" ]]; then
  [[ -f "${{@: -1}}" ]]
  exit $?
fi
exit 1
''',
            )
            retry_env = env_with_path(retry_bin)
            result = self.run_script("make-dmg.sh", env=retry_env)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(attempts_file.read_text().strip(), "3")
            self.assertEqual(
                (self.root / "dist/release" / self.dmg_name).read_text(), TEST_MESSAGE
            )

        with self.subTest("persistent resource busy stops after 3 attempts"):
            attempts_file = self.root / "hdiutil-busy-forever.txt"
            busy_bin = self.root / "busy-hdiutil-bin"
            busy_bin.mkdir()
            write_executable(
                busy_bin / "hdiutil",
                f'''#!/bin/zsh
{FAKE_HDIUTIL_QUIET}if [[ "$1" == "create" ]]; then
  count=0
  [[ -f "{attempts_file}" ]] && count=$(<"{attempts_file}")
  count=$(( count + 1 ))
  print -r -- "$count" > "{attempts_file}"
  print -u2 "hdiutil: create failed - Resource busy"
  exit 1
fi
exit 1
''',
            )
            busy_env = env_with_path(busy_bin)
            result = self.run_script("make-dmg.sh", env=busy_env)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(attempts_file.read_text().strip(), "3")
            self.assertIn("Resource busy", result.stderr)

    def test_verify_release_artifacts_require_notes_flag_preserves_downloaded_mode(self):
        staged = self.root / "staged release"
        self.make_artifacts(staged)
        result = self.run_script("verify-release-artifacts.sh", staged)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        result = self.run_script("verify-release-artifacts.sh", "--require-release-notes", staged)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Release notes are missing", result.stderr)
        (staged / "RELEASE_NOTES.md").write_text("")
        result = self.run_script("verify-release-artifacts.sh", "--require-release-notes", staged)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Release notes are empty", result.stderr)
        (staged / "RELEASE_NOTES.md").write_text("Fixture notes\n")
        result = self.run_script("verify-release-artifacts.sh", "--require-release-notes", staged)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_missing_signature_tool_blocks_verification(self):
        artifacts = self.root / "dist/release"
        self.make_artifacts(artifacts)
        (artifacts / "RELEASE_NOTES.md").write_text("Fixture notes\n")
        (self.tools / "sign_update").unlink()
        result = self.run_script("verify-release-artifacts.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("sign_update", result.stderr)

    def test_signature_is_verified_against_the_trusted_public_key(self):
        downloaded = self.root / "downloaded"
        self.make_artifacts(downloaded)
        result = self.run_script("verify-release-artifacts.sh", downloaded)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.update_host_info(SUPublicEDKey=TEST_WRONG_PUBLIC_KEY)
        result = self.run_script("verify-release-artifacts.sh", downloaded)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SUPublicEDKey", result.stderr)

    def test_public_key_verification_runs_before_keychain_sign_update(self):
        downloaded = self.root / "downloaded-before-keychain"
        self.make_artifacts(downloaded)
        verifier_ran = self.root / "sign-update-ran"
        write_executable(
            self.tools / "sign_update",
            f"#!/bin/zsh\ntouch '{verifier_ran}'\nexit 0\n",
        )
        self.update_host_info(SUPublicEDKey=TEST_WRONG_PUBLIC_KEY)
        result = self.run_script("verify-release-artifacts.sh", downloaded)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SUPublicEDKey", result.stderr)
        self.assertFalse(verifier_ran.exists())

    def test_missing_public_key_verifier_blocks_verification(self):
        downloaded = self.root / "downloaded"
        self.make_artifacts(downloaded)
        fake_bin = self.root / "bin"
        fake_bin.mkdir()
        os.symlink(sys.executable, fake_bin / "python3")
        result = self.run_script("verify-release-artifacts.sh", downloaded, env=dict(
            os.environ, PATH=str(fake_bin)))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("swift", result.stderr)

    def test_secret_scan_rejects_private_key_candidates_without_disclosing_them(self):
        for label, secret in (
            ("32-byte", base64.b64encode(bytes(range(32))).decode()),
            ("96-byte", base64.b64encode(bytes(range(96))).decode()),
            ("assigned-32-byte", "KEY=" + base64.b64encode(bytes(range(32))).decode()),
            ("assigned-96-byte", "KEY=" + base64.b64encode(bytes(range(96))).decode()),
        ):
            for location in ("appcast", "release-notes"):
                with self.subTest(label=label, location=location):
                    directory = self.root / f"downloaded-{label}-{location}"
                    self.make_artifacts(directory)
                    if location == "appcast":
                        appcast = directory / "appcast.xml"
                        appcast.write_text(
                            appcast.read_text() + f"<!-- {secret} -->\n"
                        )
                        self.write_checksums(directory)
                        artifact_name = "appcast.xml"
                    else:
                        (directory / "RELEASE_NOTES.md").write_text(
                            f"Fixture notes\n{secret}\n"
                        )
                        artifact_name = "RELEASE_NOTES.md"
                    result = self.run_script("verify-release-artifacts.sh", directory)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(artifact_name, result.stderr)
                    self.assertNotIn(secret.removeprefix("KEY="), result.stdout + result.stderr)

    def test_secret_scan_allows_public_key_and_checksums(self):
        downloaded = self.root / "downloaded"
        self.make_artifacts(downloaded)
        (downloaded / "RELEASE_NOTES.md").write_text(
            f"Fixture notes\nSUPublicEDKey: {TEST_PUBLIC_KEY}\n"
        )
        result = self.run_script("verify-release-artifacts.sh", downloaded)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_default_verification_still_requires_local_notes(self):
        artifacts = self.root / "dist/release"
        self.make_artifacts(artifacts)
        notes = artifacts / "RELEASE_NOTES.md"
        notes.write_text("Fixture notes\n")
        result = self.run_script("verify-release-artifacts.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        notes.unlink()
        result = self.run_script("verify-release-artifacts.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Release notes", result.stderr)

    def test_varied_xml_formatting_and_checksum_order_pass_in_both_modes(self):
        for mode, directory, arguments in self.artifact_modes():
            length = (directory / self.dmg_name).stat().st_size
            formatted = f"""<?xml version='1.0' encoding='UTF-8'?>
<rss version='2.0'
     xmlns:sparkle='http://www.andymatuschak.org/xml-namespaces/sparkle'>
  <channel>
    <link>
      {REPOSITORY_URL}
    </link>
    <item>
      <sparkle:shortVersionString>
        {HOST_VERSION}
      </sparkle:shortVersionString>
      <sparkle:version>{HOST_VERSION}</sparkle:version>
      <enclosure
        type='application/octet-stream'
        sparkle:edSignature='{TEST_SIGNATURE}'
        length='{length}'
        url='{REPOSITORY_URL}/releases/download/v{HOST_VERSION}/{self.dmg_name}' />
    </item>
  </channel>
</rss>
"""
            self.write_appcast(directory, formatted)
            for order in ((self.dmg_name, "appcast.xml"), ("appcast.xml", self.dmg_name)):
                with self.subTest(mode=mode, order=order):
                    self.write_checksums(directory, order=order)
                    result = self.run_script("verify-release-artifacts.sh", *arguments)
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_fields_split_across_two_items_are_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory).replace(
                "<enclosure ",
                "</item>\n    <item>\n      <enclosure ",
                1,
            )
            self.write_appcast(directory, xml)
        self.assert_verification_fails_in_both_modes(mutate, "exactly one update <item>")

    def test_false_match_inside_xml_comment_is_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory).replace(
                f"<sparkle:version>{HOST_VERSION}</sparkle:version>",
                f"<!-- <sparkle:version>{HOST_VERSION}</sparkle:version> -->\n"
                "      <sparkle:version>26.11.1.1</sparkle:version>",
                1,
            )
            self.write_appcast(directory, xml)
        self.assert_verification_fails_in_both_modes(
            mutate, f"does not describe version {HOST_VERSION}"
        )

    def test_malformed_appcast_xml_is_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory).replace("</channel>", "", 1)
            self.write_appcast(directory, xml)
        self.assert_verification_fails_in_both_modes(mutate, "not valid XML")

    def test_plain_http_links_are_rejected(self):
        def mutate_download(directory):
            xml = self.appcast_xml(directory).replace(
                'url="https://', 'url="http://', 1
            )
            self.write_appcast(directory, xml)

        def mutate_release_notes(directory):
            xml = self.appcast_xml(directory).replace(
                "<sparkle:releaseNotesLink>https://",
                "<sparkle:releaseNotesLink>http://",
                1,
            )
            self.write_appcast(directory, xml)

        for label, mutate in (
            ("download", mutate_download),
            ("release notes", mutate_release_notes),
        ):
            with self.subTest(link=label):
                self.assert_verification_fails_in_both_modes(mutate, "plain HTTP address")

    def test_enclosure_url_and_byte_length_must_match_exactly(self):
        def mutate_url(directory):
            xml = self.appcast_xml(directory).replace(
                f"/v{HOST_VERSION}/{self.dmg_name}",
                f"/v26.12.19.2/{self.dmg_name}",
                1,
            )
            self.write_appcast(directory, xml)

        def mutate_length(directory):
            length = (directory / self.dmg_name).stat().st_size
            xml = self.appcast_xml(directory).replace(
                f'length="{length}"', f'length="{length + 1}"', 1
            )
            self.write_appcast(directory, xml)

        for label, mutate, reason in (
            ("url", mutate_url, "does not point at"),
            ("length", mutate_length, "does not match disk image size"),
        ):
            with self.subTest(field=label):
                self.assert_verification_fails_in_both_modes(mutate, reason)

    def test_two_matching_enclosures_are_rejected(self):
        def mutate(directory):
            xml = self.appcast_xml(directory)
            start = xml.index("<enclosure ")
            end = xml.index("/>", start) + 2
            enclosure = xml[start:end]
            self.write_appcast(directory, xml.replace(enclosure, enclosure + "\n      " + enclosure, 1))
        self.assert_verification_fails_in_both_modes(
            mutate, "exactly one enclosure; found 2"
        )

    def test_checksum_set_must_contain_exactly_the_expected_entries_in_both_modes(self):
        def without(name):
            def mutate(directory):
                checksums = directory / "SHA256SUMS"
                lines = checksums.read_text().splitlines()
                checksums.write_text("".join(
                    line + "\n" for line in lines if not line.endswith("  " + name)
                ))
            return mutate

        def extra(directory):
            checksums = directory / "SHA256SUMS"
            checksums.write_text(checksums.read_text() + "0" * 64 + "  extra.txt\n")

        def duplicate(directory):
            checksums = directory / "SHA256SUMS"
            lines = checksums.read_text().splitlines()
            checksums.write_text("\n".join(lines + [lines[0]]) + "\n")

        def malformed(directory):
            checksums = directory / "SHA256SUMS"
            lines = checksums.read_text().splitlines()
            lines[0] = "not-a-checksum  " + self.dmg_name
            checksums.write_text("\n".join(lines) + "\n")

        def wrong_digest(directory):
            checksums = directory / "SHA256SUMS"
            lines = checksums.read_text().splitlines()
            _, name = lines[0].split("  ", 1)
            lines[0] = "0" * 64 + "  " + name
            checksums.write_text("\n".join(lines) + "\n")

        for label, mutate, reason in (
            ("missing appcast", without("appcast.xml"), "missing an entry for: appcast.xml"),
            ("missing dmg", without(self.dmg_name), "missing an entry for: " + self.dmg_name),
            ("extra", extra, "unexpected extra entry on line 3"),
            ("duplicate", duplicate, "duplicate entry for: " + self.dmg_name),
            ("malformed", malformed, "malformed entry on line 1"),
            ("wrong digest", wrong_digest, "Checksums do not match the artifacts"),
        ):
            with self.subTest(case=label):
                self.assert_verification_fails_in_both_modes(mutate, reason)

    def test_checksum_entries_are_validated_before_shasum_runs(self):
        fake_bin = self.root / "fake-bin"
        fake_bin.mkdir()
        marker = self.root / "shasum-ran"
        write_executable(
            fake_bin / "shasum", f"#!/bin/sh\ntouch '{marker}'\nexit 0\n"
        )
        env = env_with_path(fake_bin)
        for mode, directory, arguments in self.artifact_modes():
            with self.subTest(mode=mode):
                (directory / "SHA256SUMS").write_text("not a checksum line\n")
                result = self.run_script(
                    "verify-release-artifacts.sh", *arguments, env=env
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("malformed entry on line 1", result.stderr)
                self.assertFalse(marker.exists())

    def test_verification_redacts_untrusted_values_and_external_tool_output(self):
        marker = "SENSITIVE-MARKER-9F8E7D6C"

        def mutate_http_url(directory):
            xml = self.appcast_xml(directory).replace(
                'url="https://',
                f'url="http://example.invalid/{marker}/',
                1,
            )
            self.write_appcast(directory, xml)

        def mutate_non_https_link(directory):
            xml = self.appcast_xml(directory).replace(
                f"<sparkle:releaseNotesLink>{REPOSITORY_URL}/blob/main/CHANGELOG.md</sparkle:releaseNotesLink>",
                f"<sparkle:releaseNotesLink>ftp://example.invalid/{marker}</sparkle:releaseNotesLink>",
                1,
            )
            self.write_appcast(directory, xml)

        def mutate_length(directory):
            length = (directory / self.dmg_name).stat().st_size
            xml = self.appcast_xml(directory).replace(
                f'length="{length}"', f'length="{marker}"', 1
            )
            self.write_appcast(directory, xml)

        def mutate_extra_filename(directory):
            checksums = directory / "SHA256SUMS"
            checksums.write_text(checksums.read_text() + "0" * 64 + f"  {marker}.txt\n")

        def mutate_malformed_checksum(directory):
            (directory / "SHA256SUMS").write_text(f"{marker}  {self.dmg_name}\n")

        cases = (
            ("http-url", mutate_http_url, "plain HTTP address"),
            ("non-https-link", mutate_non_https_link, "link is not HTTPS"),
            ("length", mutate_length, "does not match disk image size"),
            ("extra-filename", mutate_extra_filename, "unexpected extra entry on line 3"),
            ("malformed-checksum", mutate_malformed_checksum, "malformed entry on line 1"),
        )
        for label, mutate, reason in cases:
            for mode, directory, arguments in self.artifact_modes():
                with self.subTest(case=label, mode=mode):
                    mutate(directory)
                    result = self.run_script("verify-release-artifacts.sh", *arguments)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(reason, result.stderr)
                    self.assertNotIn(marker, result.stdout + result.stderr)

        original_sign_update = (self.tools / "sign_update").read_text()
        try:
            write_executable(
                self.tools / "sign_update",
                f"#!/bin/zsh\nprint -r -- 'STDOUT-{marker}'\nprint -u2 -r -- 'STDERR-{marker}'\nexit 1\n",
            )
            for mode, directory, arguments in self.artifact_modes():
                with self.subTest(case="sign-update-output", mode=mode):
                    result = self.run_script("verify-release-artifacts.sh", *arguments)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("published signature", result.stderr)
                    self.assertNotIn(marker, result.stdout + result.stderr)
        finally:
            write_executable(self.tools / "sign_update", original_sign_update)

        fake_bin = self.root / "fake-shasum-bin"
        fake_bin.mkdir()
        write_executable(
            fake_bin / "shasum",
            f"#!/bin/sh\necho 'STDOUT-{marker}'\necho 'STDERR-{marker}' >&2\nexit 1\n",
        )
        env = env_with_path(fake_bin)
        for mode, directory, arguments in self.artifact_modes():
            with self.subTest(case="shasum-output", mode=mode):
                result = self.run_script(
                    "verify-release-artifacts.sh", *arguments, env=env
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Checksums do not match", result.stderr)
                self.assertNotIn(marker, result.stdout + result.stderr)

    def test_malformed_signature_fails_before_invoking_external_verifier(self):
        verifier_ran = self.root / "sign-update-ran"
        write_executable(
            self.tools / "sign_update",
            f"#!/bin/zsh\ntouch '{verifier_ran}'\nexit 0\n",
        )
        malformed_signatures = (
            ("plain-text", "invalid-signature-MARKER"),
            ("option-like", "--verify"),
            ("32-byte-base64", base64.b64encode(bytes(32)).decode()),
            ("63-byte-base64", base64.b64encode(bytes(63)).decode()),
            ("65-byte-base64", base64.b64encode(bytes(65)).decode()),
            ("invalid-chars", "!" * 86 + "=="),
            ("embedded-space", TEST_SIGNATURE[:40] + " " + TEST_SIGNATURE[40:]),
        )
        for label, bad_signature in malformed_signatures:
            for mode, directory, arguments in self.artifact_modes():
                with self.subTest(case=label, mode=mode):
                    verifier_ran.unlink(missing_ok=True)
                    self.write_appcast(
                        directory,
                        self.appcast_xml(directory, signature=bad_signature),
                    )
                    result = self.run_script("verify-release-artifacts.sh", *arguments)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("malformed EdDSA signature", result.stderr)
                    self.assertNotIn(bad_signature, result.stdout + result.stderr)
                    self.assertFalse(verifier_ran.exists())

    def test_secret_scan_rejects_pem_keys_and_token_prefixes_in_both_modes(self):
        secrets = (
            ("pem-rsa", "-----BEGIN RSA " + "PRIVATE KEY-----"),
            ("pem-openssh", "-----BEGIN OPENSSH " + "PRIVATE KEY-----"),
            ("pem-generic", "-----BEGIN " + "PRIVATE KEY-----"),
            ("ghp", "ghp_" + "A" * 24),
            ("github-pat", "github_pat_" + "B" * 24),
            ("sk", "sk-" + "C" * 24),
            ("sk-proj", "sk-proj-" + "D" * 24),
            ("aws-akia", "AKIA" + "0123456789ABCDEF"),
            ("slack", "xoxb-" + "1234567890-abcdef"),
            ("google-api", "AIza" + "E" * 35),
        )
        for label, secret in secrets:
            for mode, directory, arguments in self.artifact_modes():
                for location in ("appcast", "release-notes"):
                    with self.subTest(label=label, mode=mode, location=location):
                        self.make_artifacts(directory)
                        if location == "appcast":
                            appcast = directory / "appcast.xml"
                            appcast.write_text(
                                appcast.read_text().replace(
                                    "</item>",
                                    f"      <description>{secret}</description>\n    </item>",
                                    1,
                                )
                            )
                            self.write_checksums(directory)
                            if mode == "local":
                                (directory / "RELEASE_NOTES.md").write_text("Fixture notes\n")
                            artifact_name = "appcast.xml"
                        else:
                            (directory / "RELEASE_NOTES.md").write_text(
                                f"Fixture notes\n{secret}\n"
                            )
                            artifact_name = "RELEASE_NOTES.md"
                        result = self.run_script(
                            "verify-release-artifacts.sh", *arguments
                        )
                        self.assertNotEqual(result.returncode, 0)
                        self.assertIn(artifact_name, result.stderr)
                        self.assertNotIn(secret, result.stdout + result.stderr)

    def test_bundle_static_checks_accept_valid_fixture_at_path_with_spaces(self):
        app = self.new_bundle("Path With Spaces/Bufer")
        result = self.run_static_smoke(app)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"Static checks passed: {app.resolve()}", result.stdout)

    def test_bundle_rejects_missing_and_unexpected_resources(self):
        cases = (
            ("missing-icon", "Contents/Resources/Bufer.icns", None,
             "Host Contents/Resources"),
            ("missing-ru", "Contents/Resources/ru.lproj", None,
             "Host Contents/Resources"),
            ("missing-en", "Contents/Resources/en.lproj", None,
             "Host Contents/Resources"),
            ("extra-file", None, "Contents/Resources/Extra.txt",
             "Host Contents/Resources"),
            ("extra-lproj", None, "Contents/Resources/de.lproj",
             "Host Contents/Resources"),
        )
        for index, (name, remove, add, message) in enumerate(cases):
            with self.subTest(case=name):
                app = self.new_bundle(f"resources-{index}")
                if remove:
                    target = app / remove
                    if target.is_dir():
                        shutil.rmtree(target)
                    else:
                        target.unlink()
                if add:
                    target = app / add
                    if add.endswith(".lproj"):
                        target.mkdir()
                    else:
                        target.write_text("extra\n")
                self.sign_app_only(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_bundle_rejects_missing_extra_or_symlinked_localization_files(self):
        cases = (
            ("missing-infoplist", "Contents/Resources/ru.lproj/InfoPlist.strings", None,
             "must contain exactly [InfoPlist.strings, Localizable.strings]"),
            ("missing-localizable", "Contents/Resources/en.lproj/Localizable.strings", None,
             "must contain exactly [InfoPlist.strings, Localizable.strings]"),
            ("extra-file", None, "Contents/Resources/ru.lproj/Extra.strings",
             "must contain exactly [InfoPlist.strings, Localizable.strings]"),
            ("extra-dotfile", None, "Contents/Resources/en.lproj/.DS_Store",
             "must contain exactly [InfoPlist.strings, Localizable.strings]"),
            ("extra-dir", None, "Contents/Resources/en.lproj/subdir",
             "must contain exactly [InfoPlist.strings, Localizable.strings]"),
            ("symlinked-info", "Contents/Resources/en.lproj/InfoPlist.strings",
             "../ru.lproj/InfoPlist.strings", "regular file, not a symlink"),
            ("symlinked-localizable", "Contents/Resources/ru.lproj/Localizable.strings",
             "../en.lproj/Localizable.strings", "regular file, not a symlink"),
        )
        for index, (name, relative, value, message) in enumerate(cases):
            with self.subTest(case=name):
                app = self.new_bundle(f"lproj-{index}")
                target = app / (relative or value)
                if relative and value is None:
                    target.unlink()
                elif "symlinked" in name:
                    target.unlink()
                    target.symlink_to(value)
                elif value.endswith(("Extra.strings", ".DS_Store")):
                    target.write_text("stray\n")
                else:
                    target.mkdir()
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_bundle_rejects_empty_broken_or_swapped_strings_tables(self):
        cases = (
            ("empty", "ru", "InfoPlist.strings", "", "missing or empty", None),
            ("broken-syntax", "en", "Localizable.strings",
             '"broken" = "unterminated\n', "failed syntax check", None),
            ("swapped-localizable", "ru", "Localizable.strings",
             LOCALIZATION_TABLES[("en", "Localizable.strings")],
             "does not match source table", None),
            ("mutated-infoplist", "en", "InfoPlist.strings",
             '"CFBundleDisplayName" = "Bufer";\n"CFBundleName" = "Mutated";\n',
             "does not match source table", None),
        )
        for name, language, filename, content, message, _ in cases:
            with self.subTest(case=name):
                app = self.new_bundle(f"strings-{name}")
                target = app / "Contents" / f"Resources/{language}.lproj" / filename
                target.write_text(content)
                self.sign_app_only(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)

    def test_bundle_rejects_wrong_or_missing_localized_info_plist_entries(self):
        cases = (
            (
                "display-name-wrong",
                '"CFBundleDisplayName" = "Wrong";\n"CFBundleName" = "Bufer";\n',
                ("CFBundleDisplayName", "Bufer"),
            ),
            (
                "bundle-name-wrong",
                '"CFBundleDisplayName" = "Bufer";\n"CFBundleName" = "Wrong";\n',
                ("CFBundleName",),
            ),
            (
                "bundle-name-missing",
                '"CFBundleDisplayName" = "Bufer";\n',
                ("CFBundleName",),
            ),
        )
        for language in ("ru", "en"):
            source = (
                self.root / f"Sources/Bufer/Resources/{language}.lproj/InfoPlist.strings"
            )
            original = source.read_bytes()
            for case, content, expected_messages in cases:
                with self.subTest(language=language, case=case):
                    source.write_text(content)
                    try:
                        app = self.new_bundle(f"info-plist-{language}-{case}")
                        result = self.run_static_smoke(app)
                    finally:
                        source.write_bytes(original)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(f"Host {language}.lproj/InfoPlist.strings", result.stderr)
                    for message in expected_messages:
                        self.assertIn(message, result.stderr)

    def test_bundle_rejects_mutated_sparkle_fields(self):
        cases = (
            ("feed-insecure", {"SUFeedURL": "http://insecure.invalid/appcast.xml"},
             ("SUFeedURL", "HTTPS")),
            ("feed-mismatch", {"SUFeedURL": "https://other.invalid/appcast.xml"},
             ("SUFeedURL", "does not match")),
            ("key-short", {"SUPublicEDKey": "fixture-public-key"},
             ("SUPublicEDKey", "32-byte", "base64")),
            ("key-invalid-base64", {"SUPublicEDKey": "!" * 43 + "="},
             ("SUPublicEDKey", "32-byte")),
            ("key-wrong-length", {"SUPublicEDKey": base64.b64encode(bytes(31)).decode()},
             ("SUPublicEDKey", "32-byte")),
            ("key-mismatch", {"SUPublicEDKey": base64.b64encode(b"\x01" * 32).decode()},
             ("SUPublicEDKey", "does not match")),
            ("automatic-checks", {"SUEnableAutomaticChecks": False},
             ("SUEnableAutomaticChecks", "true")),
            ("automatic-update", {"SUAutomaticallyUpdate": True},
             ("SUAutomaticallyUpdate", "false")),
            ("check-interval", {"SUScheduledCheckInterval": 60},
             ("SUScheduledCheckInterval", "does not match")),
            ("check-interval-zero", {"SUScheduledCheckInterval": 0},
             ("SUScheduledCheckInterval", "positive integer")),
            ("check-interval-bool", {"SUScheduledCheckInterval": True},
             ("SUScheduledCheckInterval", "integer", "bool")),
            ("automatic-checks-string", {"SUEnableAutomaticChecks": "true"},
             ("SUEnableAutomaticChecks", "boolean", "str")),
            ("automatic-update-string", {"SUAutomaticallyUpdate": "false"},
             ("SUAutomaticallyUpdate", "boolean", "str")),
            ("profiling-true", {"SUEnableSystemProfiling": True},
             ("SUEnableSystemProfiling", "false")),
            ("profiling-string", {"SUEnableSystemProfiling": "false"},
             ("SUEnableSystemProfiling", "boolean")),
        )
        for name, changes, messages in cases:
            with self.subTest(field=name):
                app = self.new_bundle(f"sparkle-{name}")
                self.update_info(app, **changes)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                for message in messages:
                    self.assertIn(message, result.stderr)

    def test_bundle_allows_false_system_profiling(self):
        app = self.new_bundle("profiling-false")
        self.update_info(app, SUEnableSystemProfiling=False)
        result = self.run_static_smoke(app)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_bundle_rejects_simultaneous_source_and_packaged_update_contract_drift(self):
        cases = (
            (
                "foreign-feed",
                {"SUFeedURL": "https://other.invalid/appcast.xml"},
                ("SUFeedURL", "canonical feed URL"),
            ),
            (
                "short-interval",
                {"SUScheduledCheckInterval": 60},
                ("SUScheduledCheckInterval", "86400"),
            ),
            (
                "bool-interval",
                {"SUScheduledCheckInterval": True},
                ("SUScheduledCheckInterval", "integer", "bool"),
            ),
        )
        original_source = self.info_plist.read_bytes()
        for name, changes, messages in cases:
            with self.subTest(case=name):
                self.info_plist.write_bytes(original_source)
                self.update_host_info(**changes)
                app = self.new_bundle(f"simultaneous-{name}")
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                for message in messages:
                    self.assertIn(message, result.stderr)
        self.info_plist.write_bytes(original_source)

    def test_bundle_rejects_bad_host_fields(self):
        cases = (
            ("bundle-id", {"CFBundleIdentifier": "dev.gotacat.Other"},
             ("CFBundleIdentifier",)),
            ("display-name", {"CFBundleDisplayName": "Other"},
             ("CFBundleDisplayName",)),
            ("bundle-name", {"CFBundleName": "Other"},
             ("CFBundleName",)),
            ("development-region", {"CFBundleDevelopmentRegion": "en"},
             ("CFBundleDevelopmentRegion",)),
            ("executable", {"CFBundleExecutable": "OtherExecutable"},
             ("CFBundleExecutable", "Bufer")),
            ("package-type", {"CFBundlePackageType": "BNDL"},
             ("CFBundlePackageType", "APPL")),
            ("ui-element", {"LSUIElement": False},
             ("LSUIElement", "true")),
            ("ui-element-string", {"LSUIElement": "true"},
             ("LSUIElement", "boolean", "str")),
            ("minimum-system", {"LSMinimumSystemVersion": "15.0"},
             ("LSMinimumSystemVersion", "26.0")),
            ("icon", {"CFBundleIconFile": "Other.icns"},
             ("CFBundleIconFile", "Bufer.icns")),
            ("host-version", {"CFBundleVersion": "26.12.19.2"},
             ("Packaged CFBundleVersion", "does not match")),
            ("host-version-int", {"CFBundleVersion": 26},
             ("CFBundleVersion", "string", "int")),
            ("host-short-version", {"CFBundleShortVersionString": "26.12.18.1"},
             ("Packaged CFBundleShortVersionString", "does not match")),
            ("host-short-version-int", {"CFBundleShortVersionString": 26},
             ("CFBundleShortVersionString", "string", "int")),
        )
        for name, changes, messages in cases:
            with self.subTest(field=name):
                app = self.new_bundle(f"host-{name}")
                self.update_info(app, **changes)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("Static checks passed", result.stdout)
                for message in messages:
                    self.assertIn(message, result.stderr)

    def test_bundle_rejects_private_files_sparkle_headers_and_swiftpm_bundles(self):
        private_paths = (
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/.claude/skills/release/SKILL.md",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/.agents/skills/release/SKILL.md",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/.git/config",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/AGENTS.md",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/CLAUDE.md",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/SKILL.md",
        )
        for index, relative in enumerate(private_paths):
            with self.subTest(private=relative):
                app = self.new_bundle(f"private-{index}")
                injected = app / relative
                injected.parent.mkdir(parents=True, exist_ok=True)
                injected.write_text("private\n")
                self.sign(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("private file", result.stderr)
                component = next(
                    part for part in relative.split("/")
                    if part in {".claude", ".agents", ".git", "SKILL.md", "AGENTS.md", "CLAUDE.md"}
                )
                self.assertIn(component, result.stderr)

        header_paths = (
            "Contents/Frameworks/Sparkle.framework/Versions/B/Headers/Sparkle.h",
            "Contents/Frameworks/Sparkle.framework/Versions/B/PrivateHeaders/Sparkle.h",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Modules/module.modulemap",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/Extra.h",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/Extra.modulemap",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/Extra.swiftmodule",
            "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/Extra.swiftinterface",
        )
        for index, relative in enumerate(header_paths):
            with self.subTest(header=relative):
                app = self.new_bundle(f"header-{index}")
                injected = app / relative
                injected.parent.mkdir(parents=True, exist_ok=True)
                injected.write_text("// fixture header\n")
                self.sign(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Sparkle header", result.stderr)

        with self.subTest(swiftpm_bundle=True):
            app = self.new_bundle("swiftpm-bundle")
            bundle_dir = (
                app / "Contents/Frameworks/Sparkle.framework/Versions/B/Resources"
                / "Bufer_Bufer.bundle"
            )
            bundle_dir.mkdir(parents=True)
            (bundle_dir / "Info.plist").write_text("fixture\n")
            self.sign(app)
            result = self.run_static_smoke(app)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("SwiftPM resource bundle", result.stderr)
            self.assertIn("Bufer_Bufer.bundle", result.stderr)

    def test_bundle_rejects_non_arm64_and_universal_binaries(self):
        for name, relative in (
            ("main-x86_64", "Contents/MacOS/Bufer"),
            ("nested-x86_64", "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"),
        ):
            with self.subTest(binary=name):
                app = self.new_bundle(f"architecture-{name}")
                binary = app / relative
                shutil.copyfile(self.stub_binaries["x86_64"], binary)
                binary.chmod(0o755)
                self.sign(app)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("arm64", result.stderr)
                self.assertIn("x86_64", result.stderr)

        with self.subTest(binary="universal-nested"):
            app = self.new_bundle("architecture-universal")
            universal = universal_binary(self.root / "universal-sparkle")
            binary = app / "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"
            shutil.copyfile(universal, binary)
            binary.chmod(0o755)
            self.sign(app)
            result = self.run_static_smoke(app)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("arm64", result.stderr)
            self.assertIn("x86_64", result.stderr)

    def test_bundle_rejects_broken_or_unsafe_symlinks(self):
        outside = self.root / "outside-target"
        outside.write_text("outside\n")
        for name, target, message in (
            ("broken", "Missing", "broken"),
            ("absolute", "/tmp", "relative"),
            ("escaping", "../../../../../outside-target", "escapes"),
        ):
            with self.subTest(symlink=name):
                app = self.new_bundle(f"symlink-{name}")
                link = app / "Contents/Frameworks/Sparkle.framework/Resources"
                link.unlink()
                link.symlink_to(target)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("symlink", result.stderr)
                self.assertIn(message, result.stderr)

    def test_bundle_rejects_special_files_and_unreadable_entries(self):
        with self.subTest(case="fifo"):
            app = self.new_bundle("fifo-bundle")
            fifo_path = app / "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/pipe.fifo"
            os.mkfifo(fifo_path)
            started = time.monotonic()
            result = self.run_static_smoke(app)
            elapsed = time.monotonic() - started
            self.assertNotEqual(result.returncode, 0)
            self.assertLess(elapsed, 5.0)
            self.assertIn("special file", result.stderr)

        if os.geteuid() != 0:
            with self.subTest(case="unreadable-file"):
                app = self.new_bundle("unreadable-file")
                secret_file = app / "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/locked.dat"
                secret_file.write_bytes(b"data")
                secret_file.chmod(0o000)
                self.addCleanup(secret_file.chmod, 0o644)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Could not read bundle file header", result.stderr)

            with self.subTest(case="unreadable-dir"):
                app = self.new_bundle("unreadable-dir")
                locked_dir = app / "Contents/Frameworks/Sparkle.framework/Versions/B/Resources/locked"
                locked_dir.mkdir()
                (locked_dir / "hidden.bin").write_bytes(b"data")
                locked_dir.chmod(0o000)
                self.addCleanup(locked_dir.chmod, 0o755)
                result = self.run_static_smoke(app)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Could not traverse bundle directory", result.stderr)

    def test_bundle_rejects_invalid_signature(self):
        app = self.new_bundle("bad-signature")
        icon = app / "Contents/Resources/Bufer.icns"
        icon.write_bytes(icon.read_bytes() + b"tampered")
        result = self.run_static_smoke(app)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("Static checks passed", result.stdout)
        self.assertIn("Code signature verification failed", result.stderr)

    def test_bundle_rejects_sparkle_xpc_helper_without_runtime_flag_or_missing(self):
        self.assert_sparkle_helpers_require_runtime_and_presence((
            (
                "Downloader.xpc",
                "Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc",
                "Sparkle XPC helper is missing",
            ),
            (
                "Installer.xpc",
                "Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc",
                "Sparkle XPC helper is missing",
            ),
        ))

    def test_bundle_rejects_missing_or_non_runtime_sparkle_updater_helpers(self):
        self.assert_sparkle_helpers_require_runtime_and_presence((
            (
                "Updater.app",
                "Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app",
                "is missing from the bundle",
            ),
            (
                "Autoupdate",
                "Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate",
                "is missing from the bundle",
            ),
        ))

    def prepare_package_fixture(self, universal_sparkle=False):
        resources = self.root / "Sources/Bufer/Resources"
        (resources / "Bufer.icns").write_bytes(b"fixture icon\n")
        write_localization_tables(resources)
        bin_dir = self.root / "fake-release-bin"
        if bin_dir.exists():
            shutil.rmtree(bin_dir)
        bin_dir.mkdir()
        shutil.copy(self.stub_binaries["arm64"], bin_dir / "Bufer")
        framework = bin_dir / "Sparkle.framework"
        populate_sparkle_framework(framework, universal=universal_sparkle)
        fake_bin = self.root / "fake-package-bin"
        fake_bin.mkdir(exist_ok=True)
        write_executable(
            fake_bin / "swift",
            f'''#!/bin/sh
for arg in "$@"; do
  if [ "$arg" = "--show-bin-path" ]; then
    printf '%s\\n' '{bin_dir}'
    exit 0
  fi
done
exit 0
''',
        )
        return bin_dir, framework, fake_bin

    def test_package_app_copies_both_strings_tables_and_thins_sparkle(self):
        resources = self.root / "Sources/Bufer/Resources"
        (resources / "ru.lproj/.DS_Store").write_bytes(b"stray")
        (resources / "en.lproj/Localizable.strings~").write_text("backup\n")
        self.prepare_package_fixture(universal_sparkle=True)
        fake_bin = self.root / "fake-package-bin"
        env = env_with_path(fake_bin)
        result = self.run_script("package-app.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        packaged_app = self.root / "dist/Bufer.app"
        self.assertFalse((packaged_app / "Contents/PlugIns").exists())
        for language in ("ru", "en"):
            lproj = packaged_app / f"Contents/Resources/{language}.lproj"
            self.assertEqual(
                sorted(entry.name for entry in lproj.iterdir()),
                ["InfoPlist.strings", "Localizable.strings"],
            )
            for filename in ("Localizable.strings", "InfoPlist.strings"):
                strings = lproj / filename
                self.assertFalse(strings.is_symlink())
                self.assertEqual(strings.read_text(), LOCALIZATION_TABLES[(language, filename)])
        sparkle_binary = packaged_app / "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"
        architectures = subprocess.run(
            ["lipo", "-archs", str(sparkle_binary)],
            text=True, capture_output=True, check=True, timeout=10,
        ).stdout.strip()
        self.assertEqual(architectures, "arm64")

    def test_package_app_fails_closed_on_sparkle_special_files(self):
        _, framework, fake_bin = self.prepare_package_fixture()
        fifo_path = framework / "Versions/B/Resources/pipe.fifo"
        os.mkfifo(fifo_path)
        env = env_with_path(fake_bin)
        started = time.monotonic()
        try:
            result = self.run_script("package-app.sh", env=env)
        finally:
            fifo_path.unlink(missing_ok=True)
        elapsed = time.monotonic() - started
        self.assertNotEqual(result.returncode, 0)
        self.assertLess(elapsed, 5.0)
        self.assertIn("special file", result.stderr)

    def test_package_app_requires_all_sparkle_helpers(self):
        helpers = (
            ("Downloader.xpc", "Versions/B/XPCServices/Downloader.xpc"),
            ("Installer.xpc", "Versions/B/XPCServices/Installer.xpc"),
            ("Updater.app", "Versions/B/Updater.app"),
            ("Autoupdate", "Versions/B/Autoupdate"),
        )
        for name, relative in helpers:
            with self.subTest(helper=name):
                _, framework, fake_bin = self.prepare_package_fixture()
                target = framework / relative
                if target.is_dir():
                    shutil.rmtree(target)
                else:
                    target.unlink()
                env = env_with_path(fake_bin)
                result = self.run_script("package-app.sh", env=env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Sparkle helper is missing", result.stderr)
                self.assertIn(name, result.stderr)

    def test_package_app_refuses_symlinked_dist_and_app_and_restores_on_swap_failure(self):
        _, _, fake_bin = self.prepare_package_fixture()
        swift_marker = self.root / "swift-ran"
        swift_original = (fake_bin / "swift").read_text()
        write_executable(
            fake_bin / "swift",
            swift_original.replace("#!/bin/sh\n", f"#!/bin/sh\ntouch '{swift_marker}'\n", 1),
        )
        env = env_with_path(fake_bin)

        with self.subTest("symlinked dist/Bufer.app"):
            victim = self.root / "victim-app"
            victim.mkdir()
            victim_file = victim / "keep.txt"
            victim_file.write_text("victim\n")
            dist_dir = self.root / "dist"
            dist_dir.mkdir(exist_ok=True)
            symlink_app = dist_dir / "Bufer.app"
            symlink_app.symlink_to(victim)
            result = self.run_script("package-app.sh", env=env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("symlinked application bundle", result.stderr)
            self.assertFalse(swift_marker.exists())
            self.assertTrue(symlink_app.is_symlink())
            self.assertEqual(victim_file.read_text(), "victim\n")
            symlink_app.unlink()

        with self.subTest("symlinked dist directory"):
            dist_dir = self.root / "dist"
            shutil.rmtree(dist_dir)
            victim_dist = self.root / "victim-dist"
            victim_dist.mkdir()
            dist_dir.symlink_to(victim_dist)
            result = self.run_script("package-app.sh", env=env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("symlinked dist directory", result.stderr)
            self.assertFalse(swift_marker.exists())
            self.assertTrue(dist_dir.is_symlink())
            dist_dir.unlink()

        with self.subTest("missing required tool checked upfront"):
            minimal_bin = self.root / "minimal-package-bin"
            minimal_bin.mkdir()
            for tool in ("swift", "python3", "ditto", "strip", "codesign", "plutil"):
                resolved = shutil.which(tool, path=env["PATH"])
                if resolved:
                    os.symlink(resolved, minimal_bin / tool)
            result = self.run_script(
                "package-app.sh",
                env=dict(os.environ, PATH=str(minimal_bin)),
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Required tool is missing: lipo", result.stderr)
            self.assertFalse(swift_marker.exists())

        with self.subTest("atomic swap restores previous bundle on mv failure"):
            dist_app = self.install_dist_app()
            sentinel = dist_app / "Contents/Resources/sentinel.txt"
            sentinel.write_text("previous-bundle\n")
            swap_bin = self.root / "package-swap-fail-bin"
            swap_bin.mkdir()
            write_executable(
                swap_bin / "mv",
                '''#!/bin/zsh
if [[ "$1" == *".package-staging."* && "$2" == *"/dist/Bufer.app" ]]; then
  exit 1
fi
exec /bin/mv "$@"
''',
            )
            swap_env = env_with_path(swap_bin, fake_bin)
            result = self.run_script("package-app.sh", env=swap_env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("restored previous bundle", result.stderr)
            self.assertEqual(sentinel.read_text(), "previous-bundle\n")
            self.assert_no_staging_leftovers()

    def test_package_app_selects_codesign_flags_for_adhoc_vs_developer_id(self):
        _, _, fake_bin = self.prepare_package_fixture()
        log_file = self.install_codesign_logging_shim(fake_bin)
        base_env = env_with_path(fake_bin)

        expected_targets = [
            "Downloader.xpc",
            "Installer.xpc",
            "Updater.app",
            "Autoupdate",
            "Sparkle.framework",
            "Bufer.app",
        ]

        dev_id = "Developer ID Application: Example Corp (TEAM123456)"
        for label, identity in (
            ("adhoc-default", None),
            ("adhoc-explicit", "-"),
            ("self-signed", "Bufer Release"),
            ("developer-id", dev_id),
        ):
            with self.subTest(mode=label):
                log_file.unlink(missing_ok=True)
                run_env = dict(base_env)
                if identity is None:
                    run_env.pop("BUFER_SIGN_IDENTITY", None)
                else:
                    run_env["BUFER_SIGN_IDENTITY"] = identity
                result = self.run_script("package-app.sh", env=run_env)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

                expected_identity = "-" if identity is None else identity
                verify_calls = self.assert_codesign_sign_calls(
                    log_file,
                    expected_identity,
                    expected_identity == dev_id,
                    expected_targets,
                )
                self.assertGreaterEqual(len(verify_calls), 1)
                for args in verify_calls:
                    self.assertIn("--deep", args)
                    self.assertIn("--strict", args)

    def test_package_app_detects_developer_id_by_sha1_and_handles_security_failures(self):
        _, _, fake_bin = self.prepare_package_fixture()
        log_file = self.install_codesign_logging_shim(fake_bin)

        dev_id_sha1 = "A" * 40
        self_signed_sha1 = "F0ED347235BABE04BE4038131EF0A9A816978C41"
        security_shim = fake_bin / "security"
        write_executable(
            security_shim,
            f'''#!/bin/sh
if [ "$1" = "find-identity" ] && [ "$2" = "-v" ] && [ "$3" = "-p" ] && [ "$4" = "codesigning" ]; then
  printf '  1) {dev_id_sha1} "Developer ID Application: Example Corp (TEAM123456)"\\n'
  printf '  2) {self_signed_sha1} "Bufer Release"\\n'
  printf '     2 valid identities found\\n'
  exit 0
fi
exit 1
''',
        )
        base_env = env_with_path(fake_bin)

        for label, identity, expect_dev_id in (
            ("sha1-developer-id-upper", dev_id_sha1, True),
            ("sha1-developer-id-lower", dev_id_sha1.lower(), True),
            ("sha1-self-signed", self_signed_sha1, False),
        ):
            with self.subTest(mode=label):
                log_file.unlink(missing_ok=True)
                run_env = dict(base_env, BUFER_SIGN_IDENTITY=identity)
                result = self.run_script("package-app.sh", env=run_env)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assert_codesign_sign_calls(log_file, identity, expect_dev_id)

        with self.subTest(mode="sha1-security-fails"):
            log_file.unlink(missing_ok=True)
            write_executable(security_shim, "#!/bin/sh\nexit 1\n")
            run_env = dict(base_env, BUFER_SIGN_IDENTITY=dev_id_sha1)
            result = self.run_script("package-app.sh", env=run_env)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assert_codesign_sign_calls(log_file, dev_id_sha1, False)

        with self.subTest(mode="sha1-security-timeout"):
            log_file.unlink(missing_ok=True)
            marker = self.root / "security-timeout.pid"
            write_executable(
                security_shim,
                f"#!/bin/zsh\ntrap '' TERM\necho $$ > {shlex.quote(str(marker))}\nexec sleep 30\n",
            )
            run_env = dict(
                base_env,
                BUFER_SIGN_IDENTITY=dev_id_sha1,
                BUFER_KEYCHAIN_TIMEOUT_SECONDS="1",
            )
            started = time.monotonic()
            result = self.run_script("package-app.sh", env=run_env)
            elapsed = time.monotonic() - started
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertLess(elapsed, 6.0)
            self.assert_codesign_sign_calls(log_file, dev_id_sha1, False)
            child_pid = int(marker.read_text().strip())
            self.assert_process_exits(
                child_pid, 2, f"Timed-out security process {child_pid} was not killed"
            )

        with self.subTest(mode="sha1-security-missing"):
            log_file.unlink(missing_ok=True)
            no_security_bin = self.root / "package-no-security-bin"
            no_security_bin.mkdir()
            for source_dir in (fake_bin, Path("/bin"), Path("/usr/bin")):
                if not source_dir.is_dir():
                    continue
                for entry in source_dir.iterdir():
                    if entry.name == "security":
                        continue
                    target = no_security_bin / entry.name
                    if not target.exists() and not target.is_symlink():
                        os.symlink(entry, target)
            run_env = dict(
                os.environ,
                PATH=str(no_security_bin),
                BUFER_SIGN_IDENTITY=dev_id_sha1,
            )
            result = self.run_script("package-app.sh", env=run_env)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assert_codesign_sign_calls(log_file, dev_id_sha1, False)

    def test_package_app_rejects_invalid_keychain_timeout_and_kills_security_on_signals(self):
        _, _, fake_bin = self.prepare_package_fixture()
        log_file = self.install_codesign_logging_shim(fake_bin)
        dev_id_sha1 = "A" * 40
        security_shim = fake_bin / "security"
        security_ran = self.root / "security-ran"
        write_executable(
            security_shim,
            f"#!/bin/sh\ntouch {shlex.quote(str(security_ran))}\nexit 0\n",
        )
        base_env = env_with_path(fake_bin)

        for invalid_timeout in ("0", "-1", "abc", "01", "1.5"):
            with self.subTest(invalid_timeout=invalid_timeout):
                log_file.unlink(missing_ok=True)
                security_ran.unlink(missing_ok=True)
                run_env = dict(
                    base_env,
                    BUFER_SIGN_IDENTITY=dev_id_sha1,
                    BUFER_KEYCHAIN_TIMEOUT_SECONDS=invalid_timeout,
                )
                result = self.run_script("package-app.sh", env=run_env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(
                    "Timeout for security find-identity must be a positive integer "
                    f"number of seconds, got: {invalid_timeout}",
                    result.stderr,
                )
                self.assertFalse(security_ran.exists())
                self.assertFalse(log_file.exists())

        for signum in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            with self.subTest(signal=signum.name):
                log_file.unlink(missing_ok=True)
                marker = self.root / f"security-{signum.name.lower()}.pid"
                marker.unlink(missing_ok=True)
                write_executable(
                    security_shim,
                    f"#!/bin/zsh\ntrap '' TERM\necho $$ > {shlex.quote(str(marker))}\nexec sleep 30\n",
                )
                run_env = dict(
                    base_env,
                    BUFER_SIGN_IDENTITY=dev_id_sha1,
                    BUFER_KEYCHAIN_TIMEOUT_SECONDS="30",
                )
                wrapper = subprocess.Popen(
                    ["/bin/zsh", str(self.scripts / "package-app.sh")],
                    cwd=self.root,
                    env=run_env,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    start_new_session=True,
                )
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline and (
                    not marker.exists() or not marker.read_text().strip()
                ):
                    time.sleep(0.05)
                self.assertTrue(
                    marker.exists() and marker.read_text().strip(),
                    f"security PID marker not written for {signum.name}",
                )
                child_pid = int(marker.read_text().strip())

                started = time.monotonic()
                os.killpg(wrapper.pid, signum)
                returncode = wrapper.wait(timeout=6)
                elapsed = time.monotonic() - started
                self.assertEqual(returncode, 128 + signum)
                self.assertLess(elapsed, 5.0)
                self.assert_process_exits(
                    child_pid, 2,
                    f"Detached security process {child_pid} survived {signum.name}",
                )
                self.assertFalse(log_file.exists())

    def test_run_with_timeout_reports_diagnostic_and_kills_process_group(self):
        marker = self.root / "timeout-child.pid"
        inner = f"(trap '' TERM; exec sleep 30) & echo $! > {shlex.quote(str(marker))}; wait"
        script = (
            "source scripts/release-metadata.sh; "
            f'run_with_timeout 1 "fixture_stall" /bin/zsh -c {shlex.quote(inner)}'
        )
        started = time.monotonic()
        result = subprocess.run(
            ["/bin/zsh", "-c", script],
            cwd=self.root, text=True, capture_output=True, timeout=10,
        )
        elapsed = time.monotonic() - started
        self.assertNotEqual(result.returncode, 0)
        self.assertLess(elapsed, 5.0)
        self.assertIn(
            "Timed out waiting for fixture_stall after 1s "
            "(macOS Keychain may be waiting for interactive approval)",
            result.stderr,
        )
        child_pid = int(marker.read_text().strip())
        self.assert_process_exits(
            child_pid, 2, f"Timed-out process group child {child_pid} was not killed"
        )

        success_script = (
            "source scripts/release-metadata.sh; "
            'run_with_timeout 5 "fixture_ok" /bin/sh -c "exit 0"'
        )
        success = subprocess.run(
            ["/bin/zsh", "-c", success_script],
            cwd=self.root, text=True, capture_output=True, timeout=10,
        )
        self.assertEqual(success.returncode, 0, success.stdout + success.stderr)

    def assert_signal_kills_descendant_group(self, signum):
        name = signum.name.lower()
        marker = self.root / f"{name}-child.pid"
        inner = f"sleep 30 & echo $! > {shlex.quote(str(marker))}; wait"
        script = (
            "source scripts/release-metadata.sh; "
            f'run_with_timeout 30 "fixture_{name}" /bin/zsh -c {shlex.quote(inner)}'
        )
        wrapper = subprocess.Popen(
            ["/bin/zsh", "-c", script],
            cwd=self.root,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline and (not marker.exists() or not marker.read_text().strip()):
            time.sleep(0.05)
        self.assertTrue(marker.exists() and marker.read_text().strip(), "Child PID marker not written")
        child_pid = int(marker.read_text().strip())

        os.killpg(wrapper.pid, signum)
        wrapper.wait(timeout=5)
        self.assert_process_exits(
            child_pid, 3,
            f"Descendant child {child_pid} survived {signum.name} to run_with_timeout",
        )

    def test_run_with_timeout_sigterm_kills_descendant_process_group(self):
        self.assert_signal_kills_descendant_group(signal.SIGTERM)

    def test_run_with_timeout_sighup_kills_descendant_process_group_and_requires_python3(self):
        self.assert_signal_kills_descendant_group(signal.SIGHUP)

        empty_bin = self.root / "empty-bin"
        empty_bin.mkdir()
        missing_python = subprocess.run(
            [
                "/bin/zsh", "-c",
                'source scripts/release-metadata.sh; run_with_timeout 5 "fixture_no_py" /bin/sh -c "exit 0"',
            ],
            cwd=self.root,
            env=dict(os.environ, PATH=str(empty_bin)),
            text=True, capture_output=True, timeout=10,
        )
        self.assertNotEqual(missing_python.returncode, 0)
        self.assertIn("Required tool is missing: python3", missing_python.stderr)

    def test_run_with_timeout_repeated_signals_still_kill_term_ignoring_child(self):
        for label, first_signal, second_signal in (
            ("double-sigint", signal.SIGINT, signal.SIGINT),
            ("sigterm-then-sigint", signal.SIGTERM, signal.SIGINT),
        ):
            with self.subTest(case=label):
                marker = self.root / f"{label}-child.pid"
                marker.unlink(missing_ok=True)
                inner = (
                    "import os, signal, sys, time; "
                    "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
                    "open(sys.argv[1], 'w').write(str(os.getpid())); "
                    "time.sleep(30)"
                )
                script = (
                    "trap 'exit 130' INT; "
                    "trap 'exit 143' TERM; "
                    "source scripts/release-metadata.sh; "
                    f'run_with_timeout 30 "fixture_{label}" python3 -c {shlex.quote(inner)} {shlex.quote(str(marker))}'
                )
                wrapper = subprocess.Popen(
                    ["/bin/zsh", "-c", script],
                    cwd=self.root,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    start_new_session=True,
                )
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline and (
                    not marker.exists() or not marker.read_text().strip()
                ):
                    time.sleep(0.05)
                self.assertTrue(
                    marker.exists() and marker.read_text().strip(),
                    f"Child PID marker not written for {label}",
                )
                child_pid = int(marker.read_text().strip())

                started = time.monotonic()
                os.killpg(wrapper.pid, first_signal)
                time.sleep(0.1)
                # Confirm teardown is still inside the SIGTERM grace period when the second signal arrives.
                os.kill(child_pid, 0)
                os.killpg(wrapper.pid, second_signal)
                returncode = wrapper.wait(timeout=6)
                elapsed = time.monotonic() - started
                # zsh dispatches the trap for the later signal after run_with_timeout finishes teardown.
                self.assertEqual(returncode, 128 + second_signal)
                self.assertLess(elapsed, 5.0)
                self.assert_process_exits(
                    child_pid, 2,
                    f"TERM-ignoring child {child_pid} survived {label}",
                )

    def test_build_release_artifacts_times_out_when_generate_appcast_stalls(self):
        self.init_temp_git_repo()
        write_executable(
            self.scripts / "make-dmg.sh",
            '''#!/bin/zsh
source "${0:A:h}/release-metadata.sh"
print -r -- fixture-disk-image > "$dmg_path"
''',
        )
        write_executable(
            self.scripts / "verify-release-artifacts.sh", "#!/bin/sh\nexit 0\n"
        )
        child_marker = self.root / "generate-appcast-child.pid"
        write_executable(
            self.tools / "generate_appcast",
            f'''#!/bin/zsh
sleep 30 &
echo $! > {shlex.quote(str(child_marker))}
wait
''',
        )
        (self.root / "CHANGELOG.md").write_text(
            f"## {HOST_VERSION} — {RELEASE_DATE}\n\nFixture notes.\n"
        )
        env = dict(
            os.environ,
            BUFER_KEYCHAIN_TIMEOUT_SECONDS="1",
            BUFER_RELEASE_DIR=str(self.root / "dist/release"),
        )
        if (self.root / "dist/release").exists():
            shutil.rmtree(self.root / "dist/release")
        started = time.monotonic()
        result = self.run_script("build-release-artifacts.sh", env=env, timeout=15)
        elapsed = time.monotonic() - started
        self.assertNotEqual(result.returncode, 0)
        self.assertLess(elapsed, 6.0)
        self.assertIn(
            "Timed out waiting for generate_appcast after 1s "
            "(macOS Keychain may be waiting for interactive approval)",
            result.stderr,
        )
        if child_marker.exists():
            child_pid = int(child_marker.read_text().strip())
            self.assert_process_exits(
                child_pid, 2, f"Timed-out generate_appcast child {child_pid} was not killed"
            )
        self.assert_no_staging_leftovers()

    def test_verify_release_artifacts_times_out_when_sign_update_stalls(self):
        downloaded = self.root / "downloaded"
        self.make_artifacts(downloaded)
        marker = "SENSITIVE-TIMEOUT-MARKER"
        child_marker = self.root / "sign-update-child.pid"
        write_executable(
            self.tools / "sign_update",
            f'''#!/bin/zsh
echo "{marker}"
sleep 30 &
echo $! > {shlex.quote(str(child_marker))}
wait
''',
        )
        env = dict(os.environ, BUFER_KEYCHAIN_TIMEOUT_SECONDS="1")
        started = time.monotonic()
        result = self.run_script(
            "verify-release-artifacts.sh", downloaded, env=env, timeout=15
        )
        elapsed = time.monotonic() - started
        self.assertNotEqual(result.returncode, 0)
        self.assertLess(elapsed, 6.0)
        self.assertIn(
            "Timed out waiting for sign_update after 1s "
            "(macOS Keychain may be waiting for interactive approval)",
            result.stderr,
        )
        self.assertNotIn(marker, result.stdout + result.stderr)
        if child_marker.exists():
            child_pid = int(child_marker.read_text().strip())
            self.assert_process_exits(
                child_pid, 2, f"Timed-out sign_update child {child_pid} was not killed"
            )

    def test_release_checks_extended_secret_network_logging_and_missing_sources_guards(self):
        env, build_marker = self.prepare_guard_fixture()

        candidate = self.root / "extended-secret-candidate.txt"
        candidate.write_text("")
        subprocess.run(
            ["git", "add", "extended-secret-candidate.txt"], cwd=self.root, check=True
        )
        for label, marker in (
            ("gho", "gho_" + "A" * 24),
            ("ghu", "ghu_" + "B" * 24),
            ("ghs", "ghs_" + "C" * 24),
            ("ghr", "ghr_" + "D" * 24),
            ("aws-akia", "AKIA" + "0123456789ABCDEF"),
            ("aws-asia", "ASIA" + "FEDCBA9876543210"),
            ("slack-xoxb", "xoxb-" + "1234567890-abcdef"),
            ("google-aiza", "AIza" + "E" * 35),
        ):
            with self.subTest(secret=label):
                build_marker.unlink(missing_ok=True)
                candidate.write_text(marker + "\n")
                result = self.run_script("release-checks.sh", env=env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("extended-secret-candidate.txt", result.stderr)
                self.assertNotIn(marker, result.stdout + result.stderr)
                self.assertFalse(build_marker.exists())
        candidate.write_text("clean\n")

        probe = self.root / "Sources/Bufer/ExtraNetworkLeak.swift"
        for token in ("NWConnection", "NWBrowser", "WKWebView", "NSURLConnection"):
            with self.subTest(network_token=token):
                build_marker.unlink(missing_ok=True)
                probe.write_text(f"let leak = {token}\n")
                result = self.run_script("release-checks.sh", env=env)
                probe.unlink()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Forbidden network API", result.stderr)
                self.assertIn(token, result.stderr)
                self.assertFalse(build_marker.exists())

        monitor = self.root / "Sources/Bufer/System/ClipboardMonitor.swift"
        original_monitor = monitor.read_text()
        for label, snippet, expected in (
            ("dump", 'func leak() { dump("fixture") }\n', "dump("),
            ("swift-print", 'func leak() { Swift.print("fixture") }\n', "Swift.print("),
            ("space-before-paren", 'func leak() { print ("fixture") }\n', "print ("),
            ("oslog-call", 'let log = OSLog(subsystem: "a", category: "b")\n', "OSLog("),
            ("oslog-default", "let log = OSLog.default\n", "OSLog"),
        ):
            with self.subTest(logging_pattern=label):
                build_marker.unlink(missing_ok=True)
                monitor.write_text(original_monitor + snippet)
                result = self.run_script("release-checks.sh", env=env)
                monitor.write_text(original_monitor)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Forbidden logging call", result.stderr)
                self.assertIn(expected, result.stderr)
                self.assertFalse(build_marker.exists())

        backup_sources = self.root / "Sources-backup"
        shutil.move(str(self.root / "Sources"), str(backup_sources))
        try:
            (self.root / "Sources").symlink_to(backup_sources)
            build_marker.unlink(missing_ok=True)
            result = self.run_script("release-checks.sh", env=env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Sources directory is missing or not a directory", result.stderr)
            self.assertFalse(build_marker.exists())
        finally:
            if (self.root / "Sources").is_symlink():
                (self.root / "Sources").unlink()
            shutil.move(str(backup_sources), str(self.root / "Sources"))

    def test_build_release_artifacts_rejects_trailing_slash_symlinks_and_supports_trailing_slash_dir(self):
        self.init_temp_git_repo()
        self.install_dist_app()
        fake_bin = self.prepare_staged_build_stubs()
        base_env = env_with_path(fake_bin)

        victim = self.root / "victim-trailing"
        victim.mkdir()
        victim_sentinel = victim / "victim.txt"
        victim_sentinel.write_text("do not touch\n")
        symlink_release = self.root / "dist/symlink-trailing"
        symlink_release.parent.mkdir(parents=True, exist_ok=True)
        symlink_release.symlink_to(victim)

        for suffix in ("/", "///"):
            with self.subTest(symlink_suffix=suffix):
                result = self.run_script(
                    "build-release-artifacts.sh",
                    env=dict(base_env, BUFER_RELEASE_DIR=str(symlink_release) + suffix),
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("symlinked release directory", result.stderr)
                self.assertTrue(symlink_release.is_symlink())
                self.assertEqual(victim_sentinel.read_text(), "do not touch\n")
                self.assertFalse((victim / self.dmg_name).exists())
                self.assert_no_staging_leftovers()

        dangling = self.root / "dist/dangling-trailing"
        dangling.symlink_to(self.root / "does-not-exist")
        result = self.run_script(
            "build-release-artifacts.sh",
            env=dict(base_env, BUFER_RELEASE_DIR=str(dangling) + "/"),
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("symlinked release directory", result.stderr)
        self.assertTrue(dangling.is_symlink())
        self.assert_no_staging_leftovers()

        custom_dir = self.root / "custom-trailing-release"
        result = self.run_script(
            "build-release-artifacts.sh",
            env=dict(base_env, BUFER_RELEASE_DIR=str(custom_dir) + "/"),
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(
            sorted(path.name for path in custom_dir.iterdir()),
            sorted([self.dmg_name, "appcast.xml", "SHA256SUMS", "RELEASE_NOTES.md"]),
        )
        self.assert_no_staging_leftovers(self.root)

    def test_verify_release_artifacts_handles_long_urls_rejects_doctype_and_symlinks(self):
        long_url = (
            "https://github.com/xonika9/bufer-macos/releases/download/"
            "v26.12.19.1/abcdefghijklmnopqrstuvwxyz0123456789"
            "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/extra/path/segment/over/100/chars"
        )
        self.assertGreater(len(long_url), 120)
        markdown_url = (
            "https://example.com/documentation/releases/2026/12/19/"
            "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        )
        self.assertGreater(len(markdown_url), 120)

        downloaded = self.root / "url-notes-ok"
        self.make_artifacts(downloaded)
        (downloaded / "RELEASE_NOTES.md").write_text(
            f"Fixture notes\nSee {long_url}\n[Compare]({markdown_url})\n"
        )
        result = self.run_script("verify-release-artifacts.sh", downloaded)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

        key_32 = base64.b64encode(bytes(range(32))).decode()
        key_96 = base64.b64encode(bytes(range(96))).decode()
        key_108 = base64.b64encode(bytes(range(80))).decode()
        self.assertGreaterEqual(len(key_108), 100)
        url_with_token = "https://example.invalid/?token=" + "ghp_" + "Z" * 24
        for label, payload, secret_fragment in (
            ("32-byte-key-with-url", f"See {long_url}\n{key_32}\n", key_32),
            ("96-byte-key-with-url", f"See {long_url}\n{key_96}\n", key_96),
            ("100plus-base64-with-url", f"See {long_url}\n{key_108}\n", key_108),
            ("token-in-url", f"See {url_with_token}\n", "ghp_" + "Z" * 24),
        ):
            with self.subTest(secret_case=label):
                case_dir = self.root / f"url-secret-{label}"
                self.make_artifacts(case_dir)
                (case_dir / "RELEASE_NOTES.md").write_text(payload)
                result = self.run_script("verify-release-artifacts.sh", case_dir)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("RELEASE_NOTES.md", result.stderr)
                self.assertNotIn(secret_fragment, result.stdout + result.stderr)

        def inject_doctype(directory):
            xml = self.appcast_xml(directory).replace(
                "<rss ",
                '<!DOCTYPE rss [<!ENTITY xxe "injected">]>\n<rss ',
                1,
            )
            self.write_appcast(directory, xml)

        def inject_entity_only(directory):
            xml = self.appcast_xml(directory).replace(
                "<rss ",
                '<!ENTITY xxe "injected">\n<rss ',
                1,
            )
            self.write_appcast(directory, xml)

        for label, mutate in (
            ("doctype", inject_doctype),
            ("entity", inject_entity_only),
        ):
            with self.subTest(xml_decl=label):
                self.assert_verification_fails_in_both_modes(
                    mutate, "DOCTYPE or ENTITY"
                )

        real_dir = self.root / "symlink-targets"
        self.make_artifacts(real_dir)
        (real_dir / "RELEASE_NOTES.md").write_text("Fixture notes\n")
        for artifact_name in (
            self.dmg_name,
            "appcast.xml",
            "SHA256SUMS",
            "RELEASE_NOTES.md",
        ):
            for mode, directory, arguments in self.artifact_modes():
                with self.subTest(symlink_artifact=artifact_name, mode=mode):
                    target = directory / artifact_name
                    target.unlink(missing_ok=True)
                    target.symlink_to(real_dir / artifact_name)
                    result = self.run_script(
                        "verify-release-artifacts.sh", *arguments
                    )
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("not a symlink", result.stderr)

    def test_package_app_rejects_non_arm64_app_and_sparkle_binaries(self):
        with self.subTest(case="x86_64-host-executable"):
            bin_dir, _, fake_bin = self.prepare_package_fixture()
            shutil.copyfile(self.stub_binaries["x86_64"], bin_dir / "Bufer")
            (bin_dir / "Bufer").chmod(0o755)
            env = env_with_path(fake_bin)
            result = self.run_script("package-app.sh", env=env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Release executable must be arm64 only", result.stderr)
            self.assertFalse((self.root / "dist/Bufer.app").exists())

        with self.subTest(case="universal-host-executable"):
            bin_dir, _, fake_bin = self.prepare_package_fixture()
            universal = universal_binary(self.root / "universal-bufer")
            shutil.copyfile(universal, bin_dir / "Bufer")
            (bin_dir / "Bufer").chmod(0o755)
            env = env_with_path(fake_bin)
            result = self.run_script("package-app.sh", env=env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Release executable must be arm64 only", result.stderr)
            self.assertFalse((self.root / "dist/Bufer.app").exists())

        with self.subTest(case="x86_64-only-sparkle-binary"):
            _, framework, fake_bin = self.prepare_package_fixture()
            sparkle_bin = framework / "Versions/B/Sparkle"
            shutil.copyfile(self.stub_binaries["x86_64"], sparkle_bin)
            sparkle_bin.chmod(0o755)
            env = env_with_path(fake_bin)
            result = self.run_script("package-app.sh", env=env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Unexpected architecture", result.stderr)
            self.assertFalse((self.root / "dist/Bufer.app").exists())

    def test_build_release_artifacts_and_make_dmg_support_spaces_in_release_dir(self):
        self.init_temp_git_repo()
        self.install_dist_app()
        fake_bin = self.prepare_staged_build_stubs()
        spaced_release = self.root / "dist/release with spaces/build 1"
        env = env_with_path(
            fake_bin,
            BUFER_RELEASE_DIR=str(spaced_release),
        )

        dmg_result = self.run_script("make-dmg.sh", env=env)
        self.assertEqual(dmg_result.returncode, 0, dmg_result.stdout + dmg_result.stderr)
        self.assertTrue((spaced_release / self.dmg_name).is_file())

        result = self.run_script("build-release-artifacts.sh", env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(
            sorted(path.name for path in spaced_release.iterdir()),
            sorted([self.dmg_name, "appcast.xml", "SHA256SUMS", "RELEASE_NOTES.md"]),
        )
        self.assert_no_staging_leftovers(spaced_release.parent)
        verify = self.run_script(
            "verify-release-artifacts.sh",
            "--require-release-notes",
            spaced_release,
            env=env,
        )
        self.assertEqual(verify.returncode, 0, verify.stdout + verify.stderr)


FAKE_APP_SCRIPT = r'''#!/usr/bin/env python3
import fcntl
import os
from pathlib import Path
import signal
import sys
import time

data_dir_raw = os.environ.get("BUFER_DATA_DIR")
if not data_dir_raw:
    sys.exit(2)
data_dir = Path(data_dir_raw)
lock_path = data_dir / "dev.gotacat.Bufer.instance.lock"
state = Path(os.environ["FAKE_APP_STATE"])
scenario = os.environ.get("FAKE_APP_SCENARIO", "normal")


def log(message):
    with open(state / "events.log", "a") as handle:
        handle.write("{} {}\n".format(os.getpid(), message))


def install_handlers():
    def handler(signum, frame):
        log("signal {}".format(signum))
        with open(state / "signal.marker", "a") as handle:
            handle.write("{} {}\n".format(os.getpid(), signum))
        sys.exit(128 + signum)
    signal.signal(signal.SIGTERM, handler)
    signal.signal(signal.SIGINT, handler)


launches = state / "launches"
count = int(launches.read_text()) if launches.exists() else 0
count += 1
launches.write_text(str(count))
(state / "data_dir.txt").write_text(str(data_dir))
log("launch {} {} disable_updater={} disable_link_previews={}".format(
    count,
    scenario,
    os.environ.get("BUFER_DISABLE_UPDATER", ""),
    os.environ.get("BUFER_DISABLE_LINK_PREVIEWS", ""),
))
if count == 1:
    (state / "primary.pid").write_text("{}\n".format(os.getpid()))
elif count == 2:
    (state / "second.pid").write_text("{}\n".format(os.getpid()))

if scenario == "primary_exit" and count == 1:
    log("primary_exit")
    sys.exit(1)

if scenario == "hung_second" and count >= 2:
    install_handlers()
    log("second_hung")
    while True:
        time.sleep(1)

os.makedirs(data_dir, exist_ok=True)
descriptor = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
try:
    fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    os.close(descriptor)
    if scenario == "second_exit_after_snapshot":
        install_handlers()
        deadline = time.monotonic() + 10
        while not (state / "live-snapshot").exists() and time.monotonic() < deadline:
            time.sleep(0.02)
    log("secondary_exit")
    sys.exit(0)

install_handlers()
log("primary_claimed")
while True:
    time.sleep(1)
'''


class SmokeTestScriptTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="bufer-smoke-tests-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.home = self.root / "home"
        self.home.mkdir()
        self.tmpdir = self.root / "tmp"
        self.tmpdir.mkdir()
        self.scripts = self.root / "scripts"
        self.scripts.mkdir()
        for name in ("release-metadata.sh", "smoke-test-app.sh"):
            shutil.copy2(REPOSITORY / "scripts" / name, self.scripts / name)
        resources = self.root / "Sources/Bufer/Resources"
        resources.mkdir(parents=True)
        (resources / "Bufer-Info.plist").write_bytes(
            plistlib.dumps(host_plist_values())
        )
        write_localization_tables(resources)

        self.bin = self.root / "bin"
        self.bin.mkdir()
        write_executable(self.bin / "codesign", '''#!/bin/sh
case " $* " in
  *" -dv "*) echo "CodeDirectory v=20500 size=518 flags=0x10002(adhoc,runtime) hashes=5+7 location=embedded" >&2 ;;
esac
exit 0
''')
        write_executable(self.bin / "lipo", "#!/bin/sh\necho arm64\n")
        self.state = self.root / "state"
        self.state.mkdir()
        self.addCleanup(self.cleanup_fixture_processes)

        self.app = self.root / "Path With Spaces/Bufer.app"
        contents = self.app / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        (contents / "Resources").mkdir()
        (contents / "Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc").mkdir(parents=True)
        (contents / "Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc").mkdir(parents=True)
        (contents / "Frameworks/Sparkle.framework/Versions/B/Updater.app").mkdir(parents=True)
        (contents / "Frameworks/Sparkle.framework/Versions/B/Autoupdate").write_text(
            "fixture autoupdate\n"
        )
        (contents / "Resources/Bufer.icns").write_bytes(b"fixture icon")
        for language in ("ru", "en"):
            language_dir = contents / f"Resources/{language}.lproj"
            language_dir.mkdir()
            for filename in ("Localizable.strings", "InfoPlist.strings"):
                (language_dir / filename).write_text(
                    LOCALIZATION_TABLES[(language, filename)]
                )
        (contents / "Info.plist").write_bytes(plistlib.dumps(host_plist_values()))
        write_executable(contents / "MacOS/Bufer", FAKE_APP_SCRIPT)

    def run_smoke(self, scenario, extra_env=None, app_path=None):
        env = env_with_path(
            self.bin,
            HOME=str(self.home),
            TMPDIR=str(self.tmpdir),
            BUFER_SMOKE_STATIC_ONLY="0",
            FAKE_APP_SCENARIO=scenario,
            FAKE_APP_STATE=str(self.state),
        )
        if extra_env:
            env.update(extra_env)
        target = self.app if app_path is None else app_path
        return subprocess.run(
            ["/bin/zsh", str(self.scripts / "smoke-test-app.sh"), str(target)],
            cwd=self.root, env=env, text=True, capture_output=True, timeout=30,
        )

    def read_pid(self, name):
        path = self.state / name
        return int(path.read_text().strip())

    def process_running(self, pid):
        result = subprocess.run(
            ["/bin/ps", "-p", str(pid), "-o", "stat="],
            text=True, capture_output=True,
        )
        state = result.stdout.strip()
        return result.returncode == 0 and bool(state) and not state.startswith("Z")

    def wait_not_running(self, pid, timeout=2):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if not self.process_running(pid):
                return True
            time.sleep(0.05)
        return not self.process_running(pid)

    def cleanup_fixture_processes(self):
        for marker in self.state.glob("*.pid"):
            try:
                pid = int(marker.read_text().strip())
            except (OSError, ValueError):
                continue
            result = subprocess.run(
                ["/bin/ps", "-p", str(pid), "-o", "command="],
                text=True, capture_output=True,
            )
            if str(self.app) not in result.stdout and str(self.app.resolve()) not in result.stdout:
                continue
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            self.wait_not_running(pid)

    def test_smoke_test_passes_for_bundle_path_with_spaces_with_isolated_data_dir(self):
        result = self.run_smoke("normal")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"Smoke test passed: {self.app.resolve()}", result.stdout)
        events = (self.state / "events.log").read_text()
        self.assertIn("launch 1 normal disable_updater=1 disable_link_previews=1", events)
        self.assertIn("primary_claimed", events)
        self.assertIn("launch 2 normal disable_updater=1 disable_link_previews=1", events)
        self.assertIn("secondary_exit", events)
        data_dir = Path((self.state / "data_dir.txt").read_text().strip())
        self.assertTrue(data_dir.resolve().is_relative_to(self.tmpdir.resolve()))
        self.assertFalse(
            data_dir.resolve().is_relative_to(
                (self.home / "Library/Application Support/Bufer").resolve()
            )
        )
        self.assertFalse(data_dir.exists())
        self.assertEqual(list(self.tmpdir.iterdir()), [])
        self.assertFalse((self.home / "Library/Application Support/Bufer").exists())
        primary_pid = self.read_pid("primary.pid")
        second_pid = self.read_pid("second.pid")
        self.assertTrue(self.wait_not_running(primary_pid))
        self.assertTrue(self.wait_not_running(second_pid))
        signals = (self.state / "signal.marker").read_text()
        self.assertIn(f"{primary_pid} 15", signals)
        self.assertNotIn(f"{second_pid} ", signals)

    def test_static_only_skips_launching_and_cleanup(self):
        result = self.run_smoke(
            "normal", extra_env={"BUFER_SMOKE_STATIC_ONLY": "1"}
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"Static checks passed: {self.app.resolve()}", result.stdout)
        self.assertFalse((self.state / "events.log").exists())
        self.assertEqual(list(self.tmpdir.iterdir()), [])

    def test_smoke_test_rejects_installed_copy_in_full_mode_but_allows_static_only(self):
        system_apps = self.root / "Applications"
        system_installed = system_apps / "Bufer.app"
        shutil.copytree(self.app, system_installed)
        user_installed = self.home / "Applications/Bufer.app"
        user_installed.parent.mkdir(parents=True)
        shutil.copytree(self.app, user_installed)
        cases = (
            (
                "system /Applications",
                system_installed,
                {"BUFER_SMOKE_SYSTEM_APPLICATIONS_DIR": str(system_apps)},
            ),
            ("user ~/Applications", user_installed, {}),
        )
        for label, installed_app, base_env in cases:
            with self.subTest(location=label):
                events_log = self.state / "events.log"
                events_log.unlink(missing_ok=True)
                full_result = self.run_smoke(
                    "normal", extra_env=base_env, app_path=installed_app
                )
                self.assertNotEqual(full_result.returncode, 0)
                self.assertIn("Refusing to run full smoke test against an installed copy", full_result.stderr)
                self.assertIn("BUFER_SMOKE_STATIC_ONLY=1", full_result.stderr)
                self.assertFalse(events_log.exists())

                static_result = self.run_smoke(
                    "normal",
                    extra_env=dict(base_env, BUFER_SMOKE_STATIC_ONLY="1"),
                    app_path=installed_app,
                )
                self.assertEqual(
                    static_result.returncode, 0,
                    static_result.stdout + static_result.stderr,
                )
                self.assertIn(
                    f"Static checks passed: {installed_app.resolve()}",
                    static_result.stdout,
                )
                self.assertFalse(events_log.exists())

    def test_smoke_test_detects_busy_lock_without_launching(self):
        data_dir = self.root / "busy-data"
        data_dir.mkdir(mode=0o700)
        lock_path = data_dir / "dev.gotacat.Bufer.instance.lock"
        descriptor = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
        self.addCleanup(os.close, descriptor)
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        result = self.run_smoke(
            "normal", extra_env={"BUFER_SMOKE_DATA_DIR": str(data_dir)}
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("already owns this user session", result.stderr)
        self.assertIn("dev.gotacat.Bufer", result.stderr)
        self.assertIn(str(lock_path), result.stderr)
        self.assertIn("Quit the running copy", result.stderr)
        self.assertFalse((self.state / "events.log").exists())

    def test_primary_exit_is_detected(self):
        started = time.monotonic()
        result = self.run_smoke("primary_exit")
        elapsed = time.monotonic() - started
        self.assertNotEqual(result.returncode, 0)
        self.assertLess(elapsed, 2.0)
        self.assertIn("Application exited during smoke test", result.stderr)
        events = (self.state / "events.log").read_text()
        self.assertIn("primary_exit", events)
        self.assertNotIn("launch 2", events)

    def test_smoke_test_rejects_symlinked_data_dir_and_lock(self):
        with self.subTest("symlinked BUFER_SMOKE_DATA_DIR"):
            victim_dir = self.root / "victim-smoke-data"
            victim_dir.mkdir(mode=0o700)
            symlink_dir = self.root / "symlink-smoke-data"
            symlink_dir.symlink_to(victim_dir)
            for candidate in (
                str(symlink_dir),
                str(symlink_dir) + "/",
                str(symlink_dir) + "///",
            ):
                result = self.run_smoke(
                    "normal", extra_env={"BUFER_SMOKE_DATA_DIR": candidate}
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("symlinked BUFER_SMOKE_DATA_DIR", result.stderr)
                self.assertFalse((self.state / "events.log").exists())

        with self.subTest("symlinked session lock"):
            real_dir = self.root / "real-smoke-data"
            real_dir.mkdir(mode=0o700)
            victim_lock = self.root / "victim.lock"
            victim_lock.write_text("do-not-touch\n")
            lock_link = real_dir / "dev.gotacat.Bufer.instance.lock"
            lock_link.symlink_to(victim_lock)
            result = self.run_smoke(
                "normal", extra_env={"BUFER_SMOKE_DATA_DIR": str(real_dir)}
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("symlinked session lock", result.stderr)
            self.assertFalse((self.state / "events.log").exists())
            self.assertEqual(victim_lock.read_text(), "do-not-touch\n")

    def test_smoke_test_rejects_default_support_dir_as_data_dir(self):
        support_dir = self.home / "Library/Application Support/Bufer"
        support_dir.mkdir(parents=True, mode=0o700)
        candidates = (str(support_dir), str(support_dir) + "/", str(support_dir.parent))
        for candidate in candidates:
            with self.subTest(candidate=candidate):
                events_log = self.state / "events.log"
                events_log.unlink(missing_ok=True)
                result = self.run_smoke(
                    "normal", extra_env={"BUFER_SMOKE_DATA_DIR": candidate}
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("BUFER_SMOKE_DATA_DIR", result.stderr)
                self.assertFalse(events_log.exists())
                self.assertFalse((support_dir / "dev.gotacat.Bufer.instance.lock").exists())
                self.assertTrue(support_dir.is_dir())

    def test_hung_second_instance_times_out_and_cleans_up_owned_processes(self):
        started = time.monotonic()
        result = self.run_smoke("hung_second")
        elapsed = time.monotonic() - started
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Second instance did not exit within 5 seconds", result.stderr)
        self.assertGreaterEqual(elapsed, 4.0)
        self.assertLess(elapsed, 15.0)
        events = (self.state / "events.log").read_text()
        self.assertIn("second_hung", events)
        primary_pid = self.read_pid("primary.pid")
        second_pid = self.read_pid("second.pid")
        self.assertTrue(self.wait_not_running(primary_pid))
        self.assertTrue(self.wait_not_running(second_pid))
        self.assertIn(f"{primary_pid} signal 15", events)
        self.assertIn(f"{second_pid} signal 15", events)

    def test_unclear_ownership_aborts_without_signaling(self):
        ps_wrapper = self.bin / "ps"
        write_executable(ps_wrapper, '''#!/usr/bin/env python3
import os
import subprocess
import sys

args = sys.argv[1:]
marker = os.environ.get("FAKE_PS_STATE")
if marker and "-o" in args and any(arg.startswith("lstart") for arg in args):
    count = int(open(marker).read()) if os.path.exists(marker) else 0
    if count >= 1:
        print(("S " if "stat=" in args else "") + "Thu Jan  1 00:00:00 1970")
        sys.exit(0)
    with open(marker, "w") as handle:
        handle.write(str(count + 1))
result = subprocess.run(["/bin/ps", *args], text=True, capture_output=True)
sys.stdout.write(result.stdout)
sys.stderr.write(result.stderr)
sys.exit(result.returncode)
''')
        result = self.run_smoke(
            "normal",
            extra_env={"FAKE_PS_STATE": str(self.state / "ps-lstart-count")},
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Cannot verify ownership", result.stderr)
        self.assertIn("Refusing to signal process", result.stderr)
        primary_pid = self.read_pid("primary.pid")
        self.assertTrue(self.process_running(primary_pid))
        self.assertFalse((self.state / "signal.marker").exists())

    def install_second_instance_ps(self, body):
        """Run `body` for every ps query of the second instance's state."""
        write_executable(self.bin / "ps", f'''#!/bin/zsh
primary=$(cat "$FAKE_APP_STATE/primary.pid" 2>/dev/null)
if [[ -n "$primary" && "$2" != "$primary" && " $* " == *" stat= "* ]]; then
{body}
fi
exec /bin/ps "$@"
''')

    def test_second_instance_exiting_during_ownership_check_is_not_unclear(self):
        self.install_second_instance_ps('''  if [[ ! -e "$FAKE_APP_STATE/live-snapshot" ]]; then
    snapshot=$(/bin/ps "$@") || exit 1
    touch "$FAKE_APP_STATE/live-snapshot"
    for _ in {1..200}; do
      state=$(/bin/ps -p "$2" -o stat= 2>/dev/null) || break
      state=${state#"${state%%[![:space:]]*}"}
      [[ -z "$state" || "$state" == Z* ]] && break
      sleep 0.05
    done
    print -r -- "$snapshot"
    exit 0
  fi''')
        result = self.run_smoke("second_exit_after_snapshot")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("Cannot verify ownership", result.stderr)
        self.assertTrue((self.state / "live-snapshot").exists())
        events = (self.state / "events.log").read_text()
        self.assertIn("secondary_exit", events)

    def test_live_process_with_unreadable_state_is_unclear_and_not_signaled(self):
        self.install_second_instance_ps("  exit 1")
        result = self.run_smoke("hung_second")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Cannot verify ownership", result.stderr)
        self.assertIn("Refusing to signal process", result.stderr)
        primary_pid = self.read_pid("primary.pid")
        self.assertTrue(self.wait_not_running(primary_pid))
        signals = (self.state / "signal.marker").read_text()
        self.assertEqual(signals, f"{primary_pid} 15\n")


class ReplayedCase:
    """Stands in for a worker's test case, which may not be picklable."""

    def __init__(self, description):
        self.description = description

    def __str__(self):
        return self.description

    def shortDescription(self):
        return None


def run_test_in_worker(name, buffer):
    result = unittest.TestResult()
    result.buffer = buffer
    unittest.defaultTestLoader.loadTestsFromName(name, sys.modules[__name__]).run(result)
    outcome = {
        kind: [(str(case), text) for case, text in getattr(result, kind)]
        for kind in ("failures", "errors", "skipped")
    }
    outcome["errors"] += [
        (str(case), "Unexpected success\n") for case in result.unexpectedSuccesses
    ]
    outcome["durations"] = getattr(result, "collectedDurations", [])
    return outcome


class ParallelSuite:
    def __init__(self, suite):
        self.tests = list(self.flatten(suite))

    @classmethod
    def flatten(cls, suite):
        for test in suite:
            if isinstance(test, unittest.TestSuite):
                yield from cls.flatten(test)
            else:
                yield test

    def __call__(self, result):
        parallel = []
        for test in self.tests:
            if isinstance(test, (ReleaseScriptTests, SmokeTestScriptTests)):
                parallel.append(test)
            else:
                test(result)
        pool = ProcessPoolExecutor(
            max_workers=WORKER_COUNT, mp_context=multiprocessing.get_context("spawn")
        )
        try:
            futures = {
                pool.submit(
                    run_test_in_worker,
                    f"{type(test).__name__}.{test._testMethodName}", result.buffer,
                ): test
                for test in parallel
            }
            for future in as_completed(futures):
                self.replay(result, futures[future], future)
                if result.shouldStop:
                    break
        finally:
            pool.shutdown(cancel_futures=True)

    @staticmethod
    def replay(result, test, future):
        result.startTest(test)
        try:
            outcome = future.result()
        except Exception:
            result.addError(test, sys.exc_info())
        else:
            if outcome["durations"]:
                result.collectedDurations.extend(outcome["durations"])
            for case, reason in outcome["skipped"]:
                result.addSkip(ReplayedCase(case), reason)
            problems = outcome["failures"] + outcome["errors"]
            if problems:
                for kind in ("failures", "errors"):
                    getattr(result, kind).extend(
                        (ReplayedCase(case), text) for case, text in outcome[kind]
                    )
                result.stream.write("FAIL\n" if result.showAll else "F")
                result.stream.flush()
                if result.failfast:
                    result.stop()
            elif not outcome["skipped"]:
                result.addSuccess(test)
        result.stopTest(test)


class ParallelTestRunner(unittest.TextTestRunner):
    def run(self, test):
        if test.countTestCases() > 1:
            test = ParallelSuite(test)
        return super().run(test)


if __name__ == "__main__":
    # Run child `python3` from this interpreter instead of an arbitrary PATH shim.
    os.environ["PATH"] = os.pathsep.join([str(shared_python_bin()), os.environ["PATH"]])
    unittest.main(testRunner=ParallelTestRunner)
