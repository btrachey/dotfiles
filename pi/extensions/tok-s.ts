import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

/**
 * Footer metric: tokens/sec from the LLM server (context-% counter area).
 *
 * Times each assistant message: message_start stamps the request start,
 * message_end fires at completion carrying the finalized usage.output
 * count. Rate = output tokens / elapsed seconds, shown via
 * ctx.ui.setStatus() which renders in the built-in footer next to the
 * context % counter.
 *
 * Live readout: message_update fires per stream event, but usage fills in
 * only at finalization (partial carries EMPTY_USAGE), so the live number
 * is a char-count token estimate (~4 chars/token) over elapsed seconds.
 * The final message_end calculation overwrites it with the exact value.
 */
export default function (pi: ExtensionAPI) {
	// Start time (ms) of the assistant message currently streaming.
	let requestStartMs: number | null = null;
	// Last time the live estimate was rendered (throttle re-renders).
	let lastLiveRenderMs = 0;

	pi.on("session_start", async (_event, ctx) => {
		requestStartMs = null;
		lastLiveRenderMs = 0;
		ctx.ui.setStatus("tok-s", "— tok/s");
	});

	pi.on("message_start", async (event) => {
		if (event.message.role === "assistant") {
			requestStartMs = Date.now();
			lastLiveRenderMs = 0;
		}
	});

	pi.on("message_update", async (event, ctx) => {
		const msg = event.message;
		if (msg.role !== "assistant" || msg.stopReason !== "pending") return;
		const now = Date.now();
		if (now - lastLiveRenderMs < 500) return; // throttle: re-render at most ~2×/sec
		lastLiveRenderMs = now;
		// msg.timestamp is the stream-start time (see note below); usage is still
		// EMPTY_USAGE mid-stream, so estimate tokens from streamed content size.
		const elapsedSec = (now - msg.timestamp) / 1000;
		if (elapsedSec <= 0) return;
		let chars = 0;
		for (const c of msg.content) {
			if (c.type === "text") chars += c.text.length;
			else if (c.type === "thinking") chars += c.thinking.length;
		}
		const rate = chars / 4 / elapsedSec;
		ctx.ui.setStatus("tok-s", `~${rate.toFixed(0)} tok/s`);
	});

	pi.on("message_end", async (event, ctx) => {
		if (event.message.role !== "assistant") return;
		if (requestStartMs === null) return;

		const startMs = requestStartMs;
		requestStartMs = null;
		lastLiveRenderMs = 0;

		const msg = event.message;
		// NOT msg.timestamp: the message object is created at stream start and
		// mutated in place, so msg.timestamp is the request-START time
		// (openai-completions provider: output = {..., timestamp: Date.now()}
		// at stream open). Measure wall-clock between the two events instead.
		const elapsedSec = (Date.now() - startMs) / 1000;
		const output = msg.usage.output;
		if (output <= 0 || elapsedSec <= 0) return;

		const rate = output / elapsedSec;
		ctx.ui.setStatus("tok-s", `↓${rate.toFixed(0)} tok/s`);
	});

	pi.on("session_shutdown", async (_event, ctx) => {
		ctx.ui.setStatus("tok-s", undefined); // clear before teardown
	});
}
