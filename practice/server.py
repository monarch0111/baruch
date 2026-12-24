"""A practice call: you talk to an AI companion in the browser, and Baruch takes notes as on any call.

Your words are turned into text on this Mac, Claude, Codex, Antigravity or Copilot answers, and the Mac's voice speaks.
Started by practice/start.sh. Only answers to this Mac's own browser.
"""
import base64, http.server, json, os, shutil, subprocess, sys, tempfile, threading, time, uuid

ROOT = sys.argv[1]
HERE = os.path.join(ROOT, "practice")
TRANSCRIBER = os.path.join(ROOT, ".build/release/transcribe-file")
COMPANIONS = json.load(open(os.path.join(HERE, "companions.json")))
RULES = """
This is a spoken video call. Everything you write is read aloud, so write only the words you say: no lists, headings, symbols or stage directions.
Keep each turn to one to three short sentences and usually end with one question. Stay in character. React to what they actually said,
push back when something is vague or unrealistic, and move the call along over about ten minutes. Their words come from speech recognition,
so work out what they meant when a word looks wrong. If they say goodbye, wrap up briefly."""


class Call:
    """One running `claude` that remembers the conversation."""

    def __init__(self, companion):
        self.voice = companion["voice"]
        self.process = subprocess.Popen(
            ["claude", "-p", "--model", "haiku", "--tools", "", "--strict-mcp-config", "--setting-sources", "",
             "--disable-slash-commands", "--no-session-persistence", "--system-prompt", companion["role"] + RULES,
             "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, cwd=tempfile.gettempdir())

    def reply(self, text):
        """Yields whole sentences as they are written, so the first can be spoken before the last exists."""
        message = {"type": "user", "message": {"role": "user", "content": text}}
        self.process.stdin.write(json.dumps(message) + "\n")
        self.process.stdin.flush()
        waiting = ""
        for line in self.process.stdout:
            event = json.loads(line)
            if event["type"] == "stream_event":
                waiting += event["event"].get("delta", {}).get("text", "")
                while (end := self.sentence_end(waiting)) > 0:
                    yield waiting[:end].strip()
                    waiting = waiting[end:]
            elif event["type"] == "result":
                if event.get("is_error"):
                    raise RuntimeError(event.get("result") or "Claude couldn't answer.")
                if waiting.strip():
                    yield waiting.strip()
                return
        raise RuntimeError("Claude stopped. Check that `claude` is logged in.")

    @staticmethod
    def sentence_end(text):
        ends = [i + 1 for i, c in enumerate(text[:-1]) if c in ".?!" and text[i + 1].isspace() and i > 12]
        return ends[0] if ends else 0

    def speak(self, text):
        with tempfile.NamedTemporaryFile(suffix=".wav") as file:
            # The text goes in on stdin, so nothing in it can be taken for an option.
            subprocess.run(["say", "-v", self.voice, "-o", file.name, "--data-format=LEI16@24000"], input=text, text=True, check=True)
            return base64.b64encode(open(file.name, "rb").read()).decode()

    def end(self):
        self.process.kill()
        self.process.wait()


class CodexCall(Call):
    """Keep the practice conversation in memory between ephemeral turns."""

    def __init__(self, companion):
        self.voice = companion["voice"]
        self.history = [companion["role"] + RULES + " Never use tools."]

    def reply(self, text):
        self.history.append("User: " + text)
        executable = shutil.which("codex") or "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        with tempfile.TemporaryDirectory() as folder:
            output = os.path.join(folder, "answer.txt")
            result = subprocess.run(
                [executable, "exec", "--ephemeral", "--ignore-user-config", "--skip-git-repo-check",
                 "--sandbox", "read-only", "--no-subagents", "-c", "features.shell_tool=false",
                 "-c", 'web_search="disabled"', "-c", 'model_reasoning_effort="low"', "-o", output, "-"],
                input="\n".join(self.history), text=True, cwd=folder, capture_output=True, timeout=45)
            if result.returncode or not os.path.isfile(output):
                raise RuntimeError("Codex couldn't answer. Check `codex login status` in Terminal.")
            with open(output) as file:
                answer = file.read().strip()
        if not answer:
            raise RuntimeError("Codex returned an empty answer.")
        self.history.append("Assistant: " + answer)
        yield answer

    def end(self):
        self.history.clear()


class AgyCall(Call):
    """One running `agy` streaming session that remembers the conversation."""

    def __init__(self, companion):
        self.voice = companion["voice"]
        self.instructions = companion["role"] + RULES + " Never use tools."
        self.started = False
        executable = shutil.which("agy") or os.path.expanduser("~/.local/bin/agy")
        self.folder = tempfile.TemporaryDirectory()
        settings_file = os.path.join(self.folder.name, "settings.json")
        with open(settings_file, "w") as file:
            json.dump({"permissions": {"deny": [
                "read_file(*)", "write_file(*)", "edit_file(*)", "command(*)", "mcp(*)", "read_url(*)", "execute_url(*)",
            ]}}, file)
        # The rules above don't cover every tool; this hook refuses them all. See Agy.swift.
        os.mkdir(os.path.join(self.folder.name, ".agents"))
        with open(os.path.join(self.folder.name, ".agents", "hooks.json"), "w") as file:
            json.dump({"baruch": {"PreToolUse": [{"matcher": "*", "hooks": [{
                "type": "command", "command": """echo '{"decision":"deny","reason":"No tools here."}'"""}]}]}}, file)
        self.executable, self.conversation = executable, None
        self.process = subprocess.Popen(
            [executable, "--input-format", "stream-json", "--output-format", "stream-json",
             "--disable-slash-commands", "--effort", "low", "--settings", settings_file],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, cwd=self.folder.name)

    def reply(self, text):
        content = (self.instructions + "\n\n" + text) if not self.started else text
        self.started = True
        message = {"event": "user", "message": {"content": content}}
        self.process.stdin.write(json.dumps(message) + "\n")
        self.process.stdin.flush()
        waiting = ""
        for line in self.process.stdout:
            try:
                event = json.loads(line)
            except json.JSONDecodeError:
                continue
            self.conversation = self.conversation or event.get("conversation_id")
            if event.get("event") == "step_update":
                step = event.get("step_update") or {}
                if step.get("step_type") == "agent_response" and step.get("text_delta"):
                    waiting += step["text_delta"]
                    while (end := self.sentence_end(waiting)) > 0:
                        yield waiting[:end].strip()
                        waiting = waiting[end:]
            elif event.get("event") == "result":
                result = event.get("result") or {}
                if result.get("status") != "SUCCESS":
                    raise RuntimeError(result.get("error") or "Antigravity CLI couldn't answer.")
                if waiting.strip():
                    yield waiting.strip()
                return
        raise RuntimeError("Antigravity CLI stopped. Check that `agy` is logged in.")

    def end(self):
        self.process.kill()
        self.process.wait()
        self.folder.cleanup()
        self.forget()

    def forget(self):
        """Agy saves every conversation. Delete this one, and the text copy that `clean` leaves behind."""
        try:
            conversation = str(uuid.UUID(self.conversation or ""))  # It becomes part of a path.
        except ValueError:
            return
        try:
            subprocess.run([self.executable, "conversations", "clean", "--yes", conversation],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15)
        except (subprocess.TimeoutExpired, OSError):
            pass
        shutil.rmtree(os.path.expanduser(f"~/.gemini/antigravity-cli/brain/{conversation}"), ignore_errors=True)


class CopilotCall(CodexCall):
    """Like Codex, a `copilot` for each turn. It gets a folder of its own, because it saves every conversation. See Copilot.swift."""

    AGENT = """---
name: baruch
description: Talks in a call.
tools: []
---
You are not a coding assistant here and you have no tools. Play the person described at the start of the message, and write only
the words they say next."""

    def reply(self, text):
        self.history.append("User: " + text)
        executable = shutil.which("copilot") or "/opt/homebrew/bin/copilot"
        with tempfile.TemporaryDirectory() as folder:
            home, work, programs, gh = (os.path.join(folder, name) for name in ("home", "work", "bin", "gh"))
            for path in (os.path.join(home, "agents"), work, programs, gh):
                os.makedirs(path)
            for path, content in (("home/config.json", json.dumps(self.account())), ("home/agents/baruch.agent.md", self.AGENT),
                                  ("home/settings.json", '{"remoteExport":false,"memory":false,"autoUpdate":false}'),
                                  ("bin/gh", "#!/bin/sh\nexit 1\n")):  # Otherwise it would use the login of GitHub's own command.
                with open(os.path.join(folder, path), "w") as file:
                    file.write(content)
            os.chmod(os.path.join(programs, "gh"), 0o700)
            keep = ("HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY")  # No tokens.
            environment = {name: os.environ[name] for name in keep if name in os.environ}
            environment.update(COPILOT_HOME=home, GH_CONFIG_DIR=gh, COPILOT_DISABLE_LOGIN_SHELL_ENV="1", COPILOT_AUTO_UPDATE="false",
                               PATH=os.pathsep.join([programs, os.path.dirname(executable), os.environ.get("PATH", "/usr/bin:/bin")]))
            process = subprocess.Popen(
                [executable, "--model", "auto", "--agent", "baruch", "--silent", "--available-tools=", "--disable-builtin-mcps",
                 "--no-custom-instructions", "--no-ask-user", "--no-auto-update", "--sync-session=off",
                 "--disable-client-telemetry", "--log-level", "none"],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, cwd=work, env=environment)
            try:
                # It must be seen to use its own folder before it gets a word.
                for _ in range(200):
                    if process.poll() is not None or os.path.isdir(os.path.join(home, "session-state")):
                        break
                    time.sleep(0.1)
                else:
                    raise RuntimeError("Copilot didn't keep to the folder it was given, so nothing was sent.")
                # Copilot attaches files named with an @.
                output, _ = process.communicate("\n".join(self.history).replace("@", "\uff20"), timeout=45)
            finally:
                process.terminate()  # Not kill, which would leave the program it starts running.
                process.wait()
            if process.returncode:
                raise RuntimeError("Copilot couldn't answer. Run `copilot login` in Terminal, then try again.")
        answer = output.replace("\uff20", "@").strip()
        if not answer:
            raise RuntimeError("Copilot returned an empty answer.")
        self.history.append("Assistant: " + answer)
        yield answer

    @staticmethod
    def account():
        """The name of the account Copilot uses, never its login."""
        try:
            with open(os.path.join(os.environ.get("COPILOT_HOME") or os.path.expanduser("~/.copilot"), "config.json")) as file:
                found = json.loads("".join(line for line in file if not line.lstrip().startswith("//")))
            last = found["lastLoggedInUser"]
            last = {"host": last["host"], "login": last["login"]}
        except (OSError, ValueError, KeyError, TypeError):
            raise RuntimeError("Copilot isn't logged in. Run `copilot login` in Terminal, then try again.") from None
        kinds = [user["kind"] for user in found.get("loggedInUsers", []) if user.get("login") == last["login"] and "kind" in user]
        return {"lastLoggedInUser": last, "loggedInUsers": [{**last, **({"kind": kinds[0]} if kinds else {})}]}


def transcribe(audio):
    with tempfile.NamedTemporaryFile(suffix=".wav") as file:
        file.write(audio)
        file.flush()
        done = subprocess.run([TRANSCRIBER, "--fast", "english", file.name], capture_output=True, text=True, timeout=60)
        if done.returncode:
            raise RuntimeError("Couldn't turn your words into text.")
        return " ".join(done.stdout.split())


class Page(http.server.BaseHTTPRequestHandler):
    call = None
    lock = threading.Lock()

    def is_ours(self):
        """Other websites must not be able to use this server through the browser."""
        here = f"127.0.0.1:{self.server.server_port}"
        return self.headers["Host"] == here and self.headers.get("Origin", f"http://{here}") == f"http://{here}"

    def answer(self, body, kind):
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if not self.is_ours():
            return self.send_error(403)
        if self.path == "/":
            return self.answer(open(os.path.join(HERE, "call.html"), "rb").read(), "text/html; charset=utf-8")
        if self.path == "/companions":
            shown = [{key: c[key] for key in ("id", "name", "job", "you", "facts")} for c in COMPANIONS]
            return self.answer(json.dumps(shown).encode(), "application/json")
        self.send_error(404)

    def do_POST(self):
        if not self.is_ours() or self.headers.get("Origin") is None:
            return self.send_error(403)
        body = self.rfile.read(min(int(self.headers.get("Content-Length", 0)), 20_000_000))
        with Page.lock:
            if self.path == "/end":
                self.hang_up()
                return self.answer(b"", "text/plain")
            self.send_response(200)
            self.send_header("Content-Type", "application/x-ndjson")
            self.end_headers()
            try:
                if self.path.startswith("/join/"):
                    self.hang_up()
                    companion = next(c for c in COMPANIONS if c["id"] == self.path.removeprefix("/join/"))
                    kinds = {"--agy": AgyCall, "--codex": CodexCall, "--copilot": CopilotCall}
                    Page.call = next((kind for option, kind in kinds.items() if option in sys.argv), Call)(companion)
                    said = "(The call has just connected. Greet them, say who you are in a few words, and ask your first question.)"
                elif self.path == "/say" and Page.call:
                    said = transcribe(body)
                    self.send({"heard": said})
                    if not any(c.isalnum() for c in said):
                        return
                else:
                    raise RuntimeError("The call has ended.")
                for sentence in Page.call.reply(said):
                    self.send({"text": sentence, "audio": Page.call.speak(sentence)})
            except (BrokenPipeError, ConnectionResetError):
                self.hang_up()  # The page was closed in the middle of an answer.
            except Exception as error:
                self.send({"error": str(error)})

    def send(self, item):
        self.wfile.write(json.dumps(item).encode() + b"\n")
        self.wfile.flush()

    @staticmethod
    def hang_up():
        if Page.call:
            Page.call.end()
            Page.call = None

    def log_message(self, *_):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)  # Any free port.
url = f"http://127.0.0.1:{server.server_port}/"
print(f"Practice call: {url}", flush=True)
if "--open" in sys.argv and subprocess.run(["open", "-a", "Google Chrome", url], stderr=subprocess.DEVNULL).returncode:
    subprocess.run(["open", url])
try:
    server.serve_forever()
except KeyboardInterrupt:
    pass
finally:
    Page.hang_up()
