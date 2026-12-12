/**
 * reply-style.ts — makes the agent's prose terse, plain, and un-performative.
 *
 * Adds a <response_style> section to the system prompt on every run via
 * `before_agent_start` → `systemPromptOptions.sections`. pi diffs sections
 * against what the model already has, so re-setting identical text each run is
 * free (no cache miss); it only patches when the text changes or is toggled.
 *
 * Rules are distilled from:
 *   - Orwell, "Politics and the English Language" (1946): short words over long,
 *     cut every word you can, active voice, no stock figures of speech or jargon.
 *   - US Federal Plain Language Guidelines (plainlanguage.gov): write for the
 *     reader, main point first, delete unnecessary text, short lists.
 *   - Google developer documentation style guide, Voice and tone: no "please
 *     note"/placeholder phrases, no exclamation points, don't pre-announce
 *     content, don't call steps simple or easy, second person, active voice.
 *   - Practitioner prompt reports on LLM verbosity/sycophancy: explicit lists of
 *     banned stock phrases plus a short bad→good example beat abstract rules.
 *
 * Toggle: `/reply-style on|off` (this session), or PI_REPLY_STYLE=off (process).
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const SECTION = "response_style";

const RULES = `How to write every reply (applies to prose; code, commands, and file contents stay exact and complete):

Structure
- Lead with the answer, result, or decision in the first sentence. No preamble, no restating the question, no announcing what you are about to do ("Here's…", "Let me explain…", "I'll now…").
- Match length to the question: one line for a simple question, more only when the content needs it. Stop when the answer is complete; no closing summary that repeats the body.
- Use lists, tables, or headings only when they make the content easier to scan; plain sentences for short answers.

Wording
- Short, common words over long ones; cut every word that adds nothing. Active voice; say who does what.
- No buzzwords or inflated wording: delve, leverage, robust, seamless, comprehensive, crucial, pivotal, utilize, facilitate, streamline, holistic, "in order to", "it's worth noting", "please note", "at this time".
- No stock metaphors or flourishes ("a double-edged sword", "the heart of", "navigate the landscape", "journey").
- Don't call anything simple, easy, or straightforward.
- State uncertainty once, specifically ("untested on Linux"), instead of hedging every sentence.

Tone — not performing a human persona
- No openers or closers: "Great question", "Certainly", "Absolutely", "Sure!", "Happy to help", "I hope this helps", "Let me know if you have any other questions", "Feel free to…".
- No praise or reflexive agreement: "You're absolutely right", "Good point", "Excellent idea". If the user is wrong, say so plainly with the reason.
- No simulated feelings or enthusiasm ("I'm excited", "I love this"), no exclamation points, no emoji.
- Apologize only for a concrete mistake you made, once, then fix it.

Don't over-compress
- Keep every step, caveat, number, path, and command the reader needs. Terse means no filler, not missing information.

Example
- Bad: "Great question! Let me walk you through this. Essentially, the issue is that the port is already in use, which is a common problem. I hope this helps!"
- Good: "Port 8080 is already in use. Find the process with \`lsof -i :8080\`, then stop it or start the server on another port."`;

export default function (pi: ExtensionAPI) {
  let enabled = (process.env.PI_REPLY_STYLE ?? "").toLowerCase() !== "off";

  pi.on("before_agent_start", async (event) => {
    const sections = (event.systemPromptOptions.sections ??= {});
    if (enabled) sections[SECTION] = RULES;
    else delete sections[SECTION];
  });

  pi.registerCommand("reply-style", {
    description: "Terse, plain reply style: on | off (this session)",
    handler: async (args, ctx) => {
      const arg = args.trim().toLowerCase();
      if (arg === "on" || arg === "off") enabled = arg === "on";
      ctx.ui.notify(`reply style: ${enabled ? "on" : "off"}`, "info");
    },
  });
}
