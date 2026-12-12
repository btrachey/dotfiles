/**
 * advisor.ts — passively reviews each completed final assistant reply (turns
 * that ended without tool calls) with a second "advisor" model and injects its
 * notes into the main conversation between agent turns.
 *
 * Mirrors the built-in oh-my-pi advisor runtime (omp `--advisor`):
 * a background model watches each turn, and its notes are injected as a
 * custom message at the turn boundary — before the agent settles — so the
 * main model sees them on the very next request, not only after the user's
 * next prompt.
 *
 * The advisor reply also carries a decision on whether the agent should start
 * a new turn to respond to the notes: the extension parses a final
 * `CONTINUE: yes|no` line and returns it as the actionable `continue` field
 * of the `turn_end` boundary result (`true` ensures one next provider
 * request). The injected custom message itself states the decision so the
 * main model knows whether to act on the notes — and, when it does, to end
 * with its complete updated answer, so the latest reply stands on its own.
 *
 * `/advisor` (or `/advisor model`) opens the SAME selection menu as the built-in
 * `/model` command — it renders the identical `ModelSelectorComponent` through
 * `ctx.ui.custom()` with the live `ModelRuntime` catalog; pick a model to assign
 * it to the advisor role. `/advisor on|off` toggles the runtime.
 *
 * Configure the advisor via a JSON config file at <agent-dir>/advisor.json
 * (default ~/.pi/agent/advisor.json; agent dir moves with PI_CODING_AGENT_DIR):
 *   { "model": "anthropic/claude-haiku-4-5", "enabled": true }
 *   model:   provider/modelId form, or bare id matched against catalogue
 *   enabled: start disabled (toggle with /advisor)
 *
 * Notes appear as a custom message (user-role to the LLM, rendered in the TUI).
 */

import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import {
	ModelSelectorComponent,
	type ExtensionAPI,
	type ExtensionContext,
	type ModelRuntime,
} from "@earendil-works/pi-coding-agent";
import type { AssistantMessage, UserMessage } from "@earendil-works/pi-ai";

const ADVISOR_SYSTEM_PROMPT = `You are the advisor. Passively review the assistant's last reply in a coding conversation and output short, concrete notes the main coding agent should see before it continues: real errors or wrong assumptions, risky or destructive actions, missed requirements from the user's request, and better approaches or files to check. Be terse (a bullet per note, <= 3 notes).

Then decide whether the main agent should start a NEW TURN right now to respond to your notes — i.e. whether the notes are actionable enough that the agent should react immediately instead of waiting for the user's next prompt.

Output format (exact):
- one terse bullet per note: "- <note>"
- a final line that is exactly "CONTINUE: yes" if the agent should start a new turn to respond to your notes, otherwise exactly "CONTINUE: no"

If the reply is sound, output exactly "OK". Do not restate the plan, do not praise, do not emit commands.`;

const MAX_NOTES_PER_UPDATE = 3;

/** Text blocks of an assistant message, joined — identity check for the context guard. */
function assistantMessageText(msg: AssistantMessage): string {
	const blocks = Array.isArray(msg.content) ? msg.content : [];
	return blocks
		.filter((c): c is { type: "text"; text: string } => c.type === "text")
		.map((c) => c.text)
		.join("\n");
}

/** Text of a user-role or custom message (content may be a string or text blocks), joined. */
function userMessageText(msg: { content?: unknown }): string {
	if (typeof msg.content === "string") return msg.content;
	const blocks = Array.isArray(msg.content) ? msg.content : [];
	return blocks
		.filter((c): c is { type: "text"; text: string } => !!c && c.type === "text" && typeof c.text === "string")
		.map((c) => c.text)
		.join("\n");
}

/** Content blocks of a user-role model message, narrowed from the string | array union. */
type UserContentBlocks = Exclude<NonNullable<UserMessage["content"]>, string>;

/**
 * `continue: true` at a turn boundary ensures one next provider request, and
 * that continuation turn itself ends as a completed turn and gets reviewed
 * again. Cap consecutive advisor-driven continuations so a hyperactive
 * advisor can't loop the agent into responding to its own feedback forever.
 */
const MAX_CONSECUTIVE_CONTINUATIONS = 2;

/** Agent config dir; same override env var pi uses for the config directory. */
function agentDir(): string {
	return process.env.PI_CODING_AGENT_DIR ?? join(homedir(), ".pi", "agent");
}

interface AdvisorConfig {
	model?: string;
	enabled?: boolean;
}

/** Read <agent-dir>/advisor.json once per session binding; missing/broken file = no model, on. */
function loadAdvisorConfig(): AdvisorConfig {
	try {
		const parsed = JSON.parse(readFileSync(join(agentDir(), "advisor.json"), "utf8")) as AdvisorConfig;
		return {
			model: typeof parsed.model === "string" ? parsed.model : "",
			enabled: parsed.enabled !== false,
		};
	} catch {
		return { model: "", enabled: true };
	}
}

interface AdvisorDecision {
	notes: string[];
	/** Whether the agent should start a new turn to respond to these notes. */
	respondNow: boolean;
}

/**
 * Parse the advisor reply into notes + the new-turn decision.
 * Returns undefined when the advisor approved ("OK") or the reply is
 * malformed (no CONTINUE line) — treat both as "nothing to inject".
 */
function parseAdvisorReply(text: string): AdvisorDecision | undefined {
	let respondNow: boolean | undefined;
	const notes: string[] = [];
	for (const rawLine of text.split("\n")) {
		const line = rawLine.trim();
		if (!line) continue;
		const decision = /^CONTINUE:\s*(yes|no)\b/i.exec(line);
		if (decision) {
			respondNow = decision[1].toLowerCase() === "yes";
			continue;
		}
		if (/^OK\.?$/i.test(line)) continue; // advisor approves; no notes
		const note = line.replace(/^[-•*]\s*/, "").trim();
		if (note) notes.push(note);
	}
	if (respondNow === undefined) return undefined; // no decision line → malformed, ignore
	return { notes: notes.slice(0, MAX_NOTES_PER_UPDATE), respondNow };
}

export default function (pi: ExtensionAPI) {
	let enabled = true;
	let advisorModelId = "";
	let consecutiveContinuations = 0;
	/**
	 * The last reviewed reply + injected notes pair. Both live in the session
	 * entry tree already; this guard protects the model-context projection
	 * only: threshold compaction runs before a required next turn (exactly
	 * what `continue: true` triggers) and replaces pre-compaction entries with
	 * the summary, dropping both from the LLM's view. The `context` handler
	 * below re-appends anything missing until the user takes over.
	 */
	let lastHandoff:
		| {
				reply: AssistantMessage;
				replyText: string;
			notes: UserMessage;
			notesBlocks: UserContentBlocks;
			notesText: string;
		  }
		| undefined;
	const aborted = new Set<AbortController>();

	function setStatus(ctx: ExtensionContext, suffix: string) {
		const model = resolveModel(ctx);
		const label = model ? `${model.provider}/${model.id}` : "no model";
		ctx.ui.setStatus("advisor", enabled ? `advisor: ${label}${suffix}` : "advisor: off");
	}

	function resolveModel(ctx: ExtensionContext) {
		if (!enabled || !advisorModelId) return undefined;
		const slash = advisorModelId.indexOf("/");
		if (slash > 0) {
			const provider = advisorModelId.slice(0, slash);
			const id = advisorModelId.slice(slash + 1);
			return ctx.modelRegistry.find(provider, id);
		}
		// getAvailable() returns the models themselves (Model[]), not wrappers.
		return ctx.modelRegistry
			.getAvailable()
			.find((model) => model.id === advisorModelId);
	}

	pi.on("session_start", async (_event, ctx) => {
		// Take defaults from the config file on every binding, reload included:
		// /reload replaces the extension runtime (per-session state resets), so the
		// re-bound instance must re-read advisor.json or it shows "advisor: no model".
		const config = loadAdvisorConfig();
		enabled = config.enabled ?? true;
		advisorModelId = config.model ?? "";
		consecutiveContinuations = 0;
		lastHandoff = undefined;
		if (!enabled || !advisorModelId) {
			setStatus(ctx, "");
			return;
		}
		if (!resolveModel(ctx)) {
			ctx.ui.notify(
				`Advisor enabled, but no model matched "${advisorModelId}" (check "model" in advisor.json).`,
				"warning",
			);
		}
		setStatus(ctx, "");
	});

	pi.on("model_select", async (_event, ctx) => {
		// Advisor model is independent of the active model; refresh status label only.
		setStatus(ctx, "");
	});

	// Passive review: await the second-model call at the turn boundary so the
	// notes (and the new-turn decision) land between agent turns, before the
	// run settles — not after the user's next prompt.
	pi.on("turn_end", async (event, ctx) => {
		if (!enabled || !resolveModel(ctx)) return;
		if (event.outcome !== "completed" || event.toolResults.length > 0) return;
		// Runaway guard: if the last continuations were already advisor-driven,
		// stop proposing new ones (and stop injecting notes) until a user run resets it.
		if (consecutiveContinuations >= MAX_CONSECUTIVE_CONTINUATIONS) return;

		// Review THIS turn's reply (event.message) — not "the last reply that
		// ended with stop", which would silently review an older reply whenever
		// this one ended another way (e.g. "length" at the token limit).
		const turnMsg = event.message;
		if (!turnMsg || !("role" in turnMsg) || turnMsg.role !== "assistant") return;
		const assistantMsg = turnMsg as AssistantMessage;
		const assistantText = assistantMessageText(assistantMsg);
		if (!assistantText.trim()) return; // nothing to review (no text in this reply)

		// The user request this reply answers: the latest user message in the branch.
		const branch = ctx.sessionManager.getBranch();
		let lastUserText = "";
		for (let i = branch.length - 1; i >= 0 && !lastUserText; i--) {
			const entry = branch[i];
			if (entry.type !== "message") continue;
			const msg = entry.message;
			if ("role" in msg && msg.role === "user") lastUserText = userMessageText(msg);
		}

		const model = resolveModel(ctx)!;
		const userMessage: UserMessage = {
			role: "user",
			content: [
				{ type: "text", text: `User request:\n${lastUserText}\n\nAssistant reply to review:\n${assistantText}` },
			],
			timestamp: Date.now(),
		};

		// Escape / run abort must cancel the review too: pi waits on this handler
		// before the turn can finish, so an unlinked call would make the user wait.
		if (ctx.signal?.aborted) return;
		const controller = new AbortController();
		aborted.add(controller);
		const onRunAbort = () => controller.abort();
		ctx.signal?.addEventListener("abort", onRunAbort, { once: true });
		try {
			const response = await ctx.modelRegistry.complete(
				model,
				{ systemPrompt: ADVISOR_SYSTEM_PROMPT, messages: [userMessage] },
				{ signal: controller.signal },
			);
			if (response.stopReason === "aborted" || controller.signal.aborted) return;
			const blocks = Array.isArray(response.content) ? response.content : [];
			const text = blocks
				.filter((c): c is { type: "text"; text: string } => c.type === "text")
				.map((c) => c.text)
				.join("\n")
				.trim();
			if (!text || /^OK\.?$/i.test(text)) return; // advisor approves
			const decision = parseAdvisorReply(text);
			if (!decision || decision.notes.length === 0) return; // nothing actionable

			if (decision.respondNow) {
				consecutiveContinuations += 1;
			} else {
				consecutiveContinuations = 0;
			}
			const shouldRespond = decision.respondNow && consecutiveContinuations <= MAX_CONSECUTIVE_CONTINUATIONS;
			// `pi -p` prints only the run's last message. A for-later note (no new
			// turn) would become that last message and blank the printed answer,
			// and nobody reads it there anyway — skip it in print mode. Notes that
			// request a new turn still apply: they improve the printed answer.
			if (!shouldRespond && ctx.mode === "print") return;

			// When asking for a new turn, make the agent's NEXT reply self-contained:
			// the user reads the latest reply (and `pi -p` prints only that), so a
			// reply that only addresses the notes would bury the original answer
			// further up the history.
			const content =
				`[advisor notes]\n${decision.notes.map((n) => `- ${n}`).join("\n")}\n\n` +
				(shouldRespond
					? "The advisor flagged the notes above: start a new turn now and address them. " +
						"Then end your reply with your COMPLETE, updated answer to the user's original request — " +
						"restate the full answer, corrected where the notes require, not just the changes. " +
						"The user reads only your latest reply and should not have to scroll back to your previous one."
					: "The advisor raised the notes above for later reference; no new turn needed right now.");

			// Record the handoff pair so the `context` guard can re-append
			// either side if compaction drops it from the projection.
			const notesBlocks: UserContentBlocks = [{ type: "text", text: content }];
			const notesMessage: UserMessage = {
				role: "user",
				content: notesBlocks,
				timestamp: Date.now(),
			};
			lastHandoff = {
				reply: assistantMsg!,
				replyText: assistantText,
				notes: notesMessage,
				notesBlocks,
				notesText: content,
			};

			// Append the custom message entry at the boundary and carry the
			// advisor's new-turn decision out as the actionable `continue`
			// field: true ensures exactly one next provider request. Returning
			// `continue` REPLACES earlier handlers' proposal, so only ever turn it
			// on — never veto a continuation another handler already asked for.
			return {
				entries: [
					...event.entries,
					{
						type: "custom_message" as const,
						customType: "advisor",
						content,
						display: true,
					},
				],
				continue: event.continue || shouldRespond,
			};
		} catch {
			// Advisor is best-effort; never break the main run.
			return undefined;
		} finally {
			ctx.signal?.removeEventListener("abort", onRunAbort);
			aborted.delete(controller);
		}
	});

	// The model-context projection is rebuilt from session entries before each
	// LLM call; compaction replaces pre-compaction entries with the summary.
	// If the reply-under-review or the advisor notes dropped out of the
	// projection (they're still on disk in the entry tree, just hidden from
	// the model), re-append them so neither side of the handoff is lost.
	pi.on("context", async (event, ctx) => {
		const handoff = lastHandoff;
		if (!handoff) return undefined;
		const hasReply = event.messages.some(
			(m) => m.role === "assistant" && assistantMessageText(m) === handoff.replyText,
		);
		// The persisted notes reach `context` as a CustomMessage (role "custom");
		// pi converts it to user-role text only AFTER context handlers run. Match
		// both forms, or the guard re-appends a duplicate on every LLM call.
		const hasNotes = event.messages.some(
			(m) => (m.role === "user" || m.role === "custom") && userMessageText(m) === handoff.notesText,
		);
		if (hasReply && hasNotes) return undefined;
		// event.messages is a deep copy without system messages, safe to extend.
		const messages = [...event.messages];
		if (!hasReply) {
			messages.push({ ...handoff.reply, content: [...handoff.reply.content] });
		}
		if (!hasNotes) {
			messages.push({ ...handoff.notes, content: [...handoff.notesBlocks] });
		}
		void ctx;
		return { messages };
	});

	// A genuine user prompt starts a fresh run; release the continuation guard
	// so the advisor can propose new turns again, and end the handoff contract
	// (the notes have been responded to; re-appending them forever would
	// duplicate context once they're natural history).
	pi.on("before_agent_start", async (event, ctx) => {
		if (event.messageType === "user") {
			consecutiveContinuations = 0;
			lastHandoff = undefined;
		}
		void ctx;
	});

	pi.on("session_shutdown", async (_event, ctx) => {
		for (const controller of aborted) controller.abort();
		aborted.clear();
		consecutiveContinuations = 0;
		void ctx;
	});

	// `/advisor [model]` opens the same selection menu as the built-in `/model`
	// command (same ModelSelectorComponent class, live ModelRuntime catalog, scoped
	// models list); `/advisor on|off` toggles the runtime.
	pi.registerCommand("advisor", {
		description: "Configure advisor: pick model (same menu as /model) or toggle on/off",
		handler: async (args, ctx) => {
			const arg = args.trim().toLowerCase();
			if (arg === "on" || arg === "off") {
				enabled = arg === "on";
				setStatus(ctx, "");
				ctx.ui.notify(
					enabled
						? resolveModel(ctx)
							? `Advisor enabled (${resolveModel(ctx)!.provider}/${resolveModel(ctx)!.id}).`
							: "Advisor enabled, but no model is assigned to the 'advisor' role."
						: "Advisor disabled.",
					"info",
				);
				return;
			}

			// Same selection menu as /model: construct the *same* ModelSelectorComponent
			// the built-in /model command renders (tui, currentModel, modelRuntime,
			// scopedModels, onSelect, onCancel). NOTE: `ctx.ui.custom()` is the
			// extension-facing host (showExtensionCustom) which passes the factory's
			// return value straight to `pushExtensionDialog()`/`showOverlay()` and later
			// renders it as a component — so the factory must return the COMPONENT
			// INSTANCE itself (it already implements render/invalidate/focused/dispose),
			// NOT the internal `{ component, focus, dispose }` descriptor that the
			// built-in /model uses through its separate internal host (showSelector).
			// Returning the descriptor object here makes the host treat it as a child
			// component, so renderChildLines() calls `.render()` on it and crashes with
			// `child.render is not a function`.
			const runtime = (ctx.modelRegistry as unknown as { runtime: ModelRuntime }).runtime;
			const selected = await ctx.ui.custom<string | null>(
				(tui, _theme, _kb, done) => {
					const selector = new ModelSelectorComponent(
						tui,
						ctx.model ?? undefined,
						runtime,
						ctx.scopedModels,
						(model) => {
							advisorModelId = `${model.provider}/${model.id}`;
							done(`${model.provider}/${model.id}`);
						},
						() => done(null),
					);
					return selector;
				},
			);

			if (selected === null) {
				ctx.ui.notify("Advisor model selection cancelled.", "info");
				return;
			}
			setStatus(ctx, "");
			ctx.ui.notify(`Advisor model set to ${selected}.`, "info");
		},
	});
}
