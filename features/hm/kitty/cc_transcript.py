# Render a Claude Code session transcript (the .jsonl file of a session) as
# markdown on stdout, for the read-only nvim view that cc_scrollback.py opens.
#
#   cc_transcript.py [--last] <session.jsonl>
#   cc_transcript.py --list <session.jsonl>
#
# --last renders only the newest turn: what Claude wrote and ran after the
# newest user prompt.
#
# --list prints the subagents of the session as a JSON array, oldest first.
# Claude Code keeps each one in <session>/subagents/agent-<id>.jsonl, with
# its type and task label in agent-<id>.meta.json. Such a file renders like
# a session transcript: pass it as <session.jsonl>.
#
# Only the conversation is rendered: user prompts, Claude's text, each tool
# call and its result. Bookkeeping entries (API request records, hook
# attachments, file snapshots) and subagent sidechains are left out.
import datetime
import glob
import json
import os
import re
import sys
from typing import Any, Iterator

# One-line summary of a tool call: the first of these input keys that is set.
SUMMARY_KEYS = (
    "description",
    "file_path",
    "path",
    "pattern",
    "query",
    "url",
    "skill",
    "prompt",
)
# Input keys that hold the body of a call, with the fence language to use.
# A background subagent gives its final answer as the input of this tool
# call, not as a text block.
HANDBACK = "SubagentHandback"
INTERRUPT = "[Request interrupted by user"
BODY_KEYS = (
    ("command", "bash"),
    ("content", ""),
    ("script", "javascript"),
    ("prompt", ""),
)


def fence(text: str, lang: str = "") -> str:
    # A fence longer than any backtick run in the text, so tool output that
    # contains fences of its own cannot close this one.
    longest = max((len(m) for m in re.findall(r"`+", text)), default=0)
    ticks = "`" * max(3, longest + 1)
    return f"{ticks}{lang}\n{text.rstrip(chr(10))}\n{ticks}"


PERSISTED = re.compile(
    r"\s*<persisted-output>\s*Output too large[^\n]*Full output saved to: (\S+)"
)


def persisted(text: str, results_dir: str) -> str:
    # Claude Code moves a large tool output to a side file,
    # <session>/tool-results/<id>.txt, and keeps only a 2 KB preview in the
    # transcript. Put the full text back. The path comes from the transcript,
    # which holds arbitrary tool output, so read it only if it is in this
    # session's own tool-results directory.
    m = PERSISTED.match(text)
    if not m or not results_dir:
        return text
    path = os.path.realpath(m.group(1))
    if os.path.dirname(path) != os.path.realpath(results_dir):
        return text
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return text


def result_text(content: Any) -> str:
    if isinstance(content, str):
        return content
    parts = []
    for block in content or []:
        if not isinstance(block, dict):
            continue
        if block.get("type") == "text":
            parts.append(block.get("text", ""))
        else:
            parts.append(f"[{block.get('type', 'unknown')} block]")
    return "\n".join(parts)


def tool_call(block: dict[str, Any]) -> str:
    name = block.get("name", "tool")
    inp = block.get("input")
    if not isinstance(inp, dict):
        inp = {}
    if name == HANDBACK and isinstance(inp.get("message"), str):
        # Markdown written for the caller: show it as text, not as JSON.
        return "### Final answer\n\n" + inp["message"].strip()
    summary = next((str(inp[k]) for k in SUMMARY_KEYS if inp.get(k)), "")
    summary = summary.split("\n", 1)[0][:200]
    out = [f"### {name}: {summary}" if summary else f"### {name}"]
    if "old_string" in inp or "new_string" in inp:
        diff = [f"-{line}" for line in str(inp.get("old_string", "")).split("\n")]
        diff += [f"+{line}" for line in str(inp.get("new_string", "")).split("\n")]
        out.append(fence("\n".join(diff), "diff"))
        return "\n\n".join(out)
    for key, lang in BODY_KEYS:
        value = inp.get(key)
        if (
            isinstance(value, str)
            and value
            and value.split("\n", 1)[0][:200] != summary
        ):
            out.append(fence(value, lang))
            return "\n\n".join(out)
    rest = {k: v for k, v in inp.items() if str(v).split("\n", 1)[0][:200] != summary}
    if rest:
        out.append(fence(json.dumps(rest, indent=2, ensure_ascii=False), "json"))
    return "\n\n".join(out)


def session_dir(path: str) -> str:
    # <dir>/<session>.jsonl keeps its side files in <dir>/<session>. A
    # subagent transcript is one of them: <dir>/<session>/subagents/<file>.
    parent = os.path.dirname(path)
    if os.path.basename(parent) == "subagents":
        return os.path.dirname(parent)
    return os.path.splitext(path)[0]


def is_agent(path: str) -> bool:
    return os.path.basename(os.path.dirname(path)) == "subagents"


def local_time(stamp: str) -> str:
    try:
        when = datetime.datetime.fromisoformat(stamp.replace("Z", "+00:00"))
    except ValueError:
        return ""
    return when.astimezone().strftime("%m-%d %H:%M")


def agents(transcript: str) -> list[dict[str, Any]]:
    out = []
    for path in glob.glob(
        os.path.join(session_dir(transcript), "subagents", "agent-*.jsonl")
    ):
        try:
            with open(path[: -len(".jsonl")] + ".meta.json", encoding="utf-8") as f:
                meta = json.load(f)
        except (OSError, ValueError):
            meta = {}
        stamp = final = ""
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                for entry in entries(f, sidechain=True):
                    stamp = stamp or str(entry.get("timestamp", ""))
                    content = (entry.get("message") or {}).get("content")
                    if entry.get("type") != "assistant" or not isinstance(
                        content, list
                    ):
                        continue
                    for block in content:
                        if not isinstance(block, dict):
                            continue
                        if (
                            block.get("type") == "text"
                            and block.get("text", "").strip()
                        ):
                            final = block["text"]
                        elif (
                            block.get("type") == "tool_use"
                            and block.get("name") == HANDBACK
                        ):
                            final = str(
                                (block.get("input") or {}).get("message") or final
                            )
        except OSError:
            continue
        if not stamp:
            # Started but wrote no conversation: nothing to open.
            continue
        # The first line of the agent's final answer, as a short statement
        # of what it found or did.
        result = next(
            (ln.strip(" #*`") for ln in final.split("\n") if ln.strip(" #*`")), ""
        )
        out.append(
            {
                "path": path,
                "type": str(meta.get("agentType") or "agent"),
                "description": str(meta.get("description") or ""),
                "finished": bool(meta.get("finished")),
                "stamp": stamp,
                "started": local_time(stamp),
                "result": result[:160].replace("\0", ""),
            }
        )
    return sorted(out, key=lambda a: a["stamp"])


def entries(lines: Iterator[str], sidechain: bool = False) -> Iterator[dict[str, Any]]:
    for line in lines:
        # Most of a transcript's bytes are API request records. Skip them
        # without a JSON parse; the file is written without spaces.
        if '"type":"user"' not in line and '"type":"assistant"' not in line:
            continue
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        # A session file holds the main conversation; every entry of a
        # subagent file is marked isSidechain.
        if (
            entry.get("type") in ("user", "assistant")
            and bool(entry.get("isSidechain")) == sidechain
        ):
            yield entry


def sections(
    lines: Iterator[str], results_dir: str = "", sidechain: bool = False
) -> Iterator[tuple[str, str]]:
    # Yields (speaker, markdown section). A heading is written only when the
    # speaker changes, so one Claude turn (text, tool, result, text) stays
    # one block.
    speaker = None
    for entry in entries(lines, sidechain):
        content = (entry.get("message") or {}).get("content")
        blocks = (
            [{"type": "text", "text": content}]
            if isinstance(content, str)
            else content or []
        )
        for block in blocks:
            if not isinstance(block, dict):
                continue
            kind = block.get("type")
            who = "Claude"
            if kind == "text":
                body = block.get("text", "").strip()
                if entry.get("type") == "user":
                    # Text that Claude Code put in, not the user: a skill
                    # body, or the summary that replaces the conversation
                    # after a compaction.
                    injected = entry.get("isMeta") or entry.get("isCompactSummary")
                    who = "Context" if injected else "User"
            elif kind == "thinking":
                body = block.get("thinking", "").strip()
                body = body and "### Thinking\n\n" + body
            elif kind == "tool_use":
                body = tool_call(block)
            elif kind == "tool_result":
                text = persisted(result_text(block.get("content")), results_dir).strip(
                    "\n"
                )
                label = "#### Error" if block.get("is_error") else "#### Result"
                body = f"{label}\n\n{fence(text)}" if text else f"{label}: (no output)"
            else:
                body = f"[{kind} block]"
            if not body:
                continue
            # Tool output can hold NUL bytes (binary files); nvim cannot put
            # them in a buffer line. Show them the way vim does.
            body = body.replace("\0", "^@")
            if who != speaker:
                speaker = who
                stamp = str(entry.get("timestamp", ""))[:19].replace("T", " ")
                yield who, f"# {who}" + (f" ({stamp} UTC)" if stamp else "")
            yield who, body


def render(
    lines: Iterator[str], results_dir: str = "", sidechain: bool = False
) -> Iterator[str]:
    # The full conversation.
    for _, section in sections(lines, results_dir, sidechain):
        yield section


def last_turn(lines: Iterator[str], results_dir: str = "") -> list[str]:
    # Everything after the newest user prompt: Claude's text, tool calls and
    # results of the current turn. If that prompt has no answer yet, the turn
    # before it. An interrupt marker is a user entry but not a new prompt.
    turn: list[str] = []
    previous: list[str] = []
    for who, section in sections(lines, results_dir):
        if who != "User":
            turn.append(section)
        elif not section.startswith(("# User", INTERRUPT)) and turn:
            previous, turn = turn, []
    return turn or previous


def main(argv: list[str]) -> int:
    flags = {a for a in argv[1:] if a in ("--last", "--list")}
    paths = [a for a in argv[1:] if a not in flags]
    if len(paths) != 1 or len(flags) > 1:
        print(
            "usage: cc_transcript.py [--last | --list] <session.jsonl>", file=sys.stderr
        )
        return 2
    path = paths[0]
    if "--list" in flags:
        json.dump(agents(path), sys.stdout)
        return 0
    results_dir = os.path.join(session_dir(path), "tool-results")
    with open(path, encoding="utf-8", errors="replace") as f:
        if "--last" in flags:
            out = iter(last_turn(f, results_dir))
        else:
            out = render(f, results_dir, is_agent(path))
        for section in out:
            sys.stdout.write(section + "\n\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
