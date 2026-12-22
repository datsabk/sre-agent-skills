// Unit tests for the Anthropic provider. The SDK client is mocked: no network,
// no API key.
import assert from "node:assert/strict";
import { test } from "node:test";
import Anthropic from "@anthropic-ai/sdk";
import { AnthropicProvider, FALLBACK_BETA, MAX_TOKENS, REFUSED_OUTPUT, costUsd } from "../anthropic-provider.mjs";

function message(overrides = {}) {
  return {
    id: "msg_test",
    type: "message",
    role: "assistant",
    model: "claude-haiku-5-5",
    stop_reason: "end_turn",
    stop_details: null,
    content: [{ type: "text", text: "hello" }],
    usage: { input_tokens: 1000, output_tokens: 200, cache_creation_input_tokens: null, cache_read_input_tokens: null },
    ...overrides,
  };
}

/** A stand-in for the SDK client that records every request body. */
function mockClient(respond = () => message()) {
  const calls = { messages: [], beta: [] };
  return {
    calls,
    messages: {
      create: async (body) => {
        calls.messages.push(body);
        return respond(body);
      },
    },
    beta: {
      messages: {
        create: async (body) => {
          calls.beta.push(body);
          return respond(body);
        },
      },
    },
  };
}

const SAMPLING = ["temperature", "top_p", "top_k"];

test("target request: one user message, top-level system, max_tokens 16000, no sampling params", async () => {
  const client = mockClient();
  const provider = new AnthropicProvider({ model: "claude-haiku-5-5", client });
  await provider.completeChat({
    system: "SKILL",
    user: "What is wrong?",
    params: { temperature: 0, top_p: 0.9, top_k: 5, max_tokens: 10 },
    tools: [{ type: "function", function: { name: "x" } }],
  });
  assert.equal(client.calls.messages.length, 1);
  assert.equal(client.calls.beta.length, 0);
  const body = client.calls.messages[0];
  assert.deepEqual(Object.keys(body).sort(), ["max_tokens", "messages", "model", "system"]);
  for (const key of SAMPLING) assert.equal(key in body, false, `${key} must not be sent`);
  assert.equal(body.model, "claude-haiku-5-5");
  assert.equal(body.max_tokens, MAX_TOKENS);
  assert.equal(MAX_TOKENS, 16000);
  assert.equal(body.system, "SKILL");
  assert.deepEqual(body.messages, [{ role: "user", content: "What is wrong?" }]);
});

test("complete() sends the prompt as the single user message with no system", async () => {
  const client = mockClient();
  const provider = new AnthropicProvider({ model: "claude-haiku-5-5", client });
  await provider.complete("just this");
  const body = client.calls.messages[0];
  assert.equal("system" in body, false);
  assert.deepEqual(body.messages, [{ role: "user", content: "just this" }]);
});

test("judge request uses the beta endpoint with server-side fallback and still no sampling params", async () => {
  const client = mockClient(() => message({ model: "claude-sonnet-5-5" }));
  const provider = new AnthropicProvider({ model: "claude-sonnet-5-5", serverSideFallback: true, client });
  await provider.completeChat({ system: "You are a strict JSON-only evaluator.", user: "grade", params: { temperature: 0 } });
  assert.equal(client.calls.messages.length, 0);
  assert.equal(client.calls.beta.length, 1);
  const body = client.calls.beta[0];
  assert.deepEqual(body.betas, [FALLBACK_BETA]);
  assert.equal(FALLBACK_BETA, "server-side-fallback-2026-07-01");
  assert.equal(body.fallbacks, "default");
  assert.equal(body.max_tokens, 16000);
  for (const key of SAMPLING) assert.equal(key in body, false, `${key} must not be sent`);
});

test("reads only text blocks", async () => {
  const client = mockClient(() =>
    message({
      content: [
        { type: "thinking", thinking: "", signature: "sig" },
        { type: "text", text: "Root cause: " },
        { type: "fallback", from: { model: "a" }, to: { model: "b" } },
        { type: "text", text: "missing key." },
      ],
    }),
  );
  const provider = new AnthropicProvider({ model: "claude-haiku-5-5", client });
  const result = await provider.completeChat({ user: "x" });
  assert.equal(result.output, "Root cause: missing key.");
  assert.equal(result.error, undefined);
});

test("a refusal becomes the output [refused] and records the category", async () => {
  const client = mockClient(() =>
    message({
      stop_reason: "refusal",
      stop_details: { type: "refusal", category: "cyber", explanation: "declined" },
      content: [{ type: "text", text: "partial text that must not be graded" }],
    }),
  );
  const provider = new AnthropicProvider({ model: "claude-haiku-5-5", client });
  const result = await provider.completeChat({ user: "x" });
  assert.equal(result.output, REFUSED_OUTPUT);
  assert.equal(REFUSED_OUTPUT, "[refused]");
  assert.equal(result.error, undefined, "a refusal is a failed answer, not a provider error");
  assert.deepEqual(result.refusal, { model: "claude-haiku-5-5", category: "cyber" });
  assert.deepEqual(provider.refusals, [{ model: "claude-haiku-5-5", category: "cyber" }]);
});

test("a refusal without stop_details records a null category", async () => {
  const client = mockClient(() => message({ stop_reason: "refusal", stop_details: null, content: [] }));
  const provider = new AnthropicProvider({ model: "claude-sonnet-5-5", serverSideFallback: true, client });
  const result = await provider.completeChat({ user: "x" });
  assert.equal(result.output, "[refused]");
  assert.equal(result.refusal.category, null);
});

test("latency, tokens and cost come from the response usage", async () => {
  const client = mockClient(() =>
    message({ usage: { input_tokens: 1_000_000, output_tokens: 1_000_000, cache_creation_input_tokens: 0, cache_read_input_tokens: 0 } }),
  );
  const provider = new AnthropicProvider({ model: "claude-haiku-5-5", client });
  const result = await provider.completeChat({ user: "x" });
  assert.equal(result.provider, "anthropic");
  assert.equal(result.model, "claude-haiku-5-5");
  assert.equal(result.inputTokens, 1_000_000);
  assert.equal(result.outputTokens, 1_000_000);
  assert.ok(Math.abs(result.costUsd - 0.6) < 1e-9, `haiku 1M in + 1M out should cost $0.60, got ${result.costUsd}`);
  assert.equal(typeof result.latencyMs, "number");
  assert.ok(result.latencyMs >= 0);
  assert.equal(provider.totals.calls, 1);
  assert.ok(Math.abs(provider.totals.costUsd - 0.6) < 1e-9);
});

test("price table: sonnet $2/$10, unknown models cost 0", () => {
  assert.ok(Math.abs(costUsd("claude-sonnet-5-5", 1_000_000, 1_000_000) - 12) < 1e-9);
  assert.ok(Math.abs(costUsd("claude-haiku-5-5", 2000, 1000) - 0.0007) < 1e-12);
  assert.equal(costUsd("claude-unknown", 1_000_000, 1_000_000), 0);
});

test("a fallback-served response is priced at the serving model when known", async () => {
  const client = mockClient(() => message({ model: "claude-haiku-5-5", usage: { input_tokens: 1_000_000, output_tokens: 0 } }));
  const provider = new AnthropicProvider({ model: "claude-sonnet-5-5", serverSideFallback: true, client });
  const result = await provider.completeChat({ user: "x" });
  assert.ok(Math.abs(result.costUsd - 0.1) < 1e-9);
});

test("configuration errors abort the run instead of being graded", async () => {
  const client = mockClient(() => {
    throw new Anthropic.AuthenticationError(401, { type: "error" }, "invalid x-api-key", new Headers());
  });
  const provider = new AnthropicProvider({ model: "claude-haiku-5-5", client });
  await assert.rejects(provider.completeChat({ user: "x" }), Anthropic.AuthenticationError);
});

test("transient errors come back as a provider error so the eval fails and the run continues", async () => {
  const client = mockClient(() => {
    throw new Anthropic.RateLimitError(429, { type: "error" }, "rate limited", new Headers());
  });
  const provider = new AnthropicProvider({ model: "claude-haiku-5-5", client });
  const result = await provider.completeChat({ user: "x" });
  assert.equal(result.output, "");
  assert.match(result.error, /429/);
  assert.equal(result.costUsd, 0);
});

test("the provider advertises a system role and no native attachments", () => {
  const provider = new AnthropicProvider({ model: "claude-haiku-5-5", client: mockClient() });
  assert.equal(provider.name, "anthropic");
  assert.equal(provider.model, "claude-haiku-5-5");
  assert.deepEqual(provider.capabilities, { systemRole: true, attachments: false, toolCalls: false });
  assert.throws(() => new AnthropicProvider({}), /model is required/);
});
