import json
import os
import tempfile
import unittest

import cc_transcript as t


def line(kind, content, **extra):
    return json.dumps(
        {"type": kind, "message": {"content": content}, **extra}, separators=(",", ":")
    )


def render(*lines):
    return list(t.render(iter(lines)))


class FenceTest(unittest.TestCase):
    def test_plain_text_gets_three_ticks(self):
        self.assertEqual(t.fence("a\n", "bash"), "```bash\na\n```")

    def test_fence_is_longer_than_inner_backticks(self):
        self.assertTrue(t.fence("x\n````\ny").startswith("`````\n"))


class ToolCallTest(unittest.TestCase):
    def test_bash_shows_description_and_command(self):
        out = t.tool_call(
            {"name": "Bash", "input": {"description": "List", "command": "ls"}}
        )
        self.assertEqual(out, "### Bash: List\n\n```bash\nls\n```")

    def test_edit_shows_diff(self):
        out = t.tool_call(
            {
                "name": "Edit",
                "input": {"file_path": "/f", "old_string": "a", "new_string": "b"},
            }
        )
        self.assertEqual(out, "### Edit: /f\n\n```diff\n-a\n+b\n```")

    def test_unknown_input_falls_back_to_json(self):
        out = t.tool_call({"name": "X", "input": {"n": 1}})
        self.assertEqual(out, '### X\n\n```json\n{\n  "n": 1\n}\n```')

    def test_summary_is_not_repeated_as_body(self):
        self.assertEqual(
            t.tool_call({"name": "Read", "input": {"file_path": "/f"}}), "### Read: /f"
        )


class PersistedTest(unittest.TestCase):
    def stub(self, path):
        return (
            "<persisted-output>\nOutput too large (50.7KB). Full output saved to: "
            f"{path}\n\nPreview (first 2KB):\nab\n...\n</persisted-output>"
        )

    def test_side_file_replaces_the_preview(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "x.txt")
            with open(path, "w") as f:
                f.write("full output\n")
            self.assertEqual(t.persisted(self.stub(path), d), "full output\n")
            out = list(
                t.render(
                    iter(
                        [
                            line(
                                "user",
                                [{"type": "tool_result", "content": self.stub(path)}],
                            )
                        ]
                    ),
                    d,
                )
            )
            self.assertEqual(out, ["# Claude", "#### Result\n\n```\nfull output\n```"])

    def test_path_outside_the_results_dir_is_not_read(self):
        with tempfile.TemporaryDirectory() as d, tempfile.TemporaryDirectory() as other:
            path = os.path.join(other, "x.txt")
            with open(path, "w") as f:
                f.write("secret")
            self.assertEqual(t.persisted(self.stub(path), d), self.stub(path))

    def test_missing_file_and_plain_text_are_unchanged(self):
        with tempfile.TemporaryDirectory() as d:
            stub = self.stub(os.path.join(d, "gone.txt"))
            self.assertEqual(t.persisted(stub, d), stub)
            self.assertEqual(t.persisted("plain", d), "plain")


class RenderTest(unittest.TestCase):
    def test_user_string_prompt(self):
        out = render(line("user", "hello", timestamp="2026-11-28T21:26:12.439Z"))
        self.assertEqual(out, ["# User (2026-11-28 21:26:12 UTC)", "hello"])

    def test_one_heading_per_speaker_run(self):
        out = render(
            line("assistant", [{"type": "text", "text": "one"}]),
            line(
                "assistant",
                [{"type": "tool_use", "name": "Read", "input": {"file_path": "/f"}}],
            ),
            line("user", [{"type": "tool_result", "content": "data"}]),
            line("assistant", [{"type": "text", "text": "two"}]),
            line("user", "next"),
        )
        self.assertEqual(
            out,
            [
                "# Claude",
                "one",
                "### Read: /f",
                "#### Result\n\n```\ndata\n```",
                "two",
                "# User",
                "next",
            ],
        )

    def test_error_and_empty_results(self):
        out = render(
            line(
                "user",
                [
                    {
                        "type": "tool_result",
                        "content": [{"type": "text", "text": "bad"}],
                        "is_error": True,
                    }
                ],
            ),
            line("user", [{"type": "tool_result", "content": ""}]),
        )
        self.assertEqual(
            out, ["# Claude", "#### Error\n\n```\nbad\n```", "#### Result: (no output)"]
        )

    def test_nul_bytes_are_made_printable(self):
        out = render(line("user", [{"type": "tool_result", "content": "a\0b"}]))
        self.assertEqual(out, ["# Claude", "#### Result\n\n```\na^@b\n```"])

    def test_meta_text_is_context_not_user(self):
        out = render(
            line("user", [{"type": "text", "text": "skill body"}], isMeta=True)
        )
        self.assertEqual(out, ["# Context", "skill body"])

    def test_compact_summary_is_context_not_user(self):
        out = render(line("user", "summary of the session", isCompactSummary=True))
        self.assertEqual(out, ["# Context", "summary of the session"])

    def test_skips_sidechains_empty_thinking_and_other_entry_types(self):
        out = render(
            line("user", "subagent prompt", isSidechain=True),
            line("assistant", [{"type": "thinking", "thinking": ""}]),
            json.dumps(
                {"type": "api-request-blob", "message": {"content": "x"}},
                separators=(",", ":"),
            ),
            'not json "type":"user"',
        )
        self.assertEqual(out, [])


class LastTurnTest(unittest.TestCase):
    def last(self, *lines):
        return t.last_turn(iter(lines))

    def test_only_output_after_newest_prompt(self):
        out = self.last(
            line("user", "one"),
            line("assistant", [{"type": "text", "text": "first"}]),
            line("user", "two"),
            line(
                "assistant",
                [{"type": "tool_use", "name": "Read", "input": {"file_path": "/f"}}],
            ),
            line("user", [{"type": "tool_result", "content": "data"}]),
            line("assistant", [{"type": "text", "text": "second"}]),
        )
        self.assertEqual(
            out, ["# Claude", "### Read: /f", "#### Result\n\n```\ndata\n```", "second"]
        )

    def test_unanswered_prompt_shows_the_turn_before(self):
        out = self.last(
            line("user", "one"),
            line("assistant", [{"type": "text", "text": "first"}]),
            line("user", "two"),
        )
        self.assertEqual(out, ["# Claude", "first"])

    def test_interrupt_marker_does_not_start_a_turn(self):
        out = self.last(
            line("user", "one"),
            line("assistant", [{"type": "text", "text": "first"}]),
            line("user", [{"type": "text", "text": "[Request interrupted by user]"}]),
        )
        self.assertEqual(out, ["# Claude", "first"])

    def test_empty_transcript(self):
        self.assertEqual(self.last(), [])


class AgentsTest(unittest.TestCase):
    def test_lists_agents_oldest_first_with_label_and_result(self):
        with tempfile.TemporaryDirectory() as d:
            sub = os.path.join(d, "sess", "subagents")
            os.makedirs(sub)

            def agent(name, stamp, meta, answer):
                path = os.path.join(sub, f"agent-{name}.jsonl")
                with open(path, "w") as f:
                    f.write(
                        line("user", "task", isSidechain=True, timestamp=stamp) + "\n"
                    )
                    f.write(
                        line(
                            "assistant",
                            [{"type": "text", "text": answer}],
                            isSidechain=True,
                        )
                        + "\n"
                    )
                if meta is not None:
                    with open(path[:-6] + ".meta.json", "w") as f:
                        json.dump(meta, f)
                return path

            new = agent("b", "2026-11-28T10:00:00Z", None, "x")
            open(os.path.join(sub, "agent-empty.jsonl"), "w").close()
            old = agent(
                "a",
                "2026-11-28T09:00:00Z",
                {"agentType": "Explore", "description": "Find it", "finished": True},
                "\n## Found\nmore",
            )
            got = t.agents(os.path.join(d, "sess.jsonl"))
            self.assertEqual([a["path"] for a in got], [old, new])
            self.assertEqual(
                (
                    got[0]["type"],
                    got[0]["description"],
                    got[0]["finished"],
                    got[0]["result"],
                ),
                ("Explore", "Find it", True, "Found"),
            )
            self.assertEqual(
                (got[1]["type"], got[1]["description"], got[1]["finished"]),
                ("agent", "", False),
            )
            # An agent file renders its sidechain entries; side files stay
            # in the session directory.
            self.assertTrue(t.is_agent(old))
            self.assertEqual(t.session_dir(old), os.path.join(d, "sess"))
            with open(old) as f:
                self.assertEqual(
                    list(t.render(f, "", True))[1:],
                    ["task", "# Claude", "## Found\nmore"],
                )

    def test_handback_tool_call_is_the_final_answer(self):
        call = {
            "type": "tool_use",
            "name": "SubagentHandback",
            "input": {"message": "Found 2 bugs.\n\n1. x"},
        }
        self.assertEqual(t.tool_call(call), "### Final answer\n\nFound 2 bugs.\n\n1. x")
        with tempfile.TemporaryDirectory() as d:
            sub = os.path.join(d, "sess", "subagents")
            os.makedirs(sub)
            with open(os.path.join(sub, "agent-a.jsonl"), "w") as f:
                f.write(
                    line(
                        "assistant",
                        [{"type": "text", "text": "working"}],
                        isSidechain=True,
                        timestamp="2026-11-28T09:00:00Z",
                    )
                    + "\n"
                )
                f.write(line("assistant", [call], isSidechain=True) + "\n")
            self.assertEqual(
                t.agents(os.path.join(d, "sess.jsonl"))[0]["result"], "Found 2 bugs."
            )

    def test_session_without_subagents(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(t.agents(os.path.join(d, "sess.jsonl")), [])
            self.assertFalse(t.is_agent(os.path.join(d, "sess.jsonl")))


if __name__ == "__main__":
    unittest.main()
