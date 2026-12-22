// anthropic-provider.mjs - an agent-skills-eval Provider backed by the official
// Anthropic SDK.
//
// Why not agent-skills-eval's OpenAI-compatible shim: current Claude models
// reject non-default temperature/top_p/top_k with a 400, so this provider sends
// no sampling parameters at all. It reads only `text` content blocks, and a
// `refusal` stop reason becomes the output "[refused]" so it grades as a
// failed answer instead of an error.
import Anthropic from "@anthropic-ai/sdk";

// USD per million tokens. Rough estimates only: the API bills from the
// response's usage, and Haiku's price is higher above 100K input tokens.
export const PRICES = {
  "claude-haiku-5-5": { input: 0.1, output: 0.5 },
  "claude-sonnet-5-5": { input: 2, output: 10 },
};

export const MAX_TOKENS = 16000;
export const REFUSED_OUTPUT = "[refused]";
export const FALLBACK_BETA = "server-side-fallback-2026-07-01";

// These errors mean the run is misconfigured (bad key, unknown model, invalid
// request), so every later call would fail the same way: abort the run rather
// than grade hundreds of error strings with a paid judge.
const FATAL_ERRORS = [
  Anthropic.AuthenticationError,
  Anthropic.PermissionDeniedError,
  Anthropic.NotFoundError,
  Anthropic.BadRequestError,
];

export function priceFor(model) {
  return PRICES[model];
}

export function costUsd(model, inputTokens, outputTokens) {
  const price = priceFor(model);
  if (!price) return 0;
  return (inputTokens * price.input + outputTokens * price.output) / 1_000_000;
}

export class AnthropicProvider {
  /**
   * @param {object} opts
   * @param {string} opts.model              Claude model id, e.g. "claude-haiku-5-5"
   * @param {boolean} [opts.serverSideFallback] use the beta endpoint with
   *   `fallbacks: "default"` (the judge), so a safety-classifier decline on a
   *   security-themed eval is retried server-side on a fallback model
   * @param {object} [opts.client]           injected SDK client (tests)
   */
  constructor({ model, serverSideFallback = false, client } = {}) {
    if (!model) throw new Error("AnthropicProvider: model is required");
    this.name = "anthropic";
    this.model = model;
    this.serverSideFallback = serverSideFallback;
    // systemRole: the skill goes in the top-level `system` field.
    // attachments: false makes agent-skills-eval inline eval files into the
    // user message, so every request is one user message.
    this.capabilities = { systemRole: true, attachments: false, toolCalls: false };
    this._client = client;
    this.totals = { calls: 0, inputTokens: 0, outputTokens: 0, costUsd: 0 };
    this.refusals = [];
  }

  get client() {
    // Zero-arg client: reads ANTHROPIC_API_KEY from the environment.
    if (!this._client) this._client = new Anthropic();
    return this._client;
  }

  async complete(prompt) {
    return this.completeChat({ user: prompt });
  }

  /**
   * agent-skills-eval passes `params` (eval or skill defaults) and possibly
   * `tools`; both are deliberately ignored. In particular temperature, top_p
   * and top_k are never forwarded.
   */
  async completeChat({ system, user }) {
    const body = {
      model: this.model,
      max_tokens: MAX_TOKENS,
      messages: [{ role: "user", content: user }],
    };
    if (system) body.system = system;

    const start = Date.now();
    let response;
    try {
      response = this.serverSideFallback
        ? await this.client.beta.messages.create({
            ...body,
            betas: [FALLBACK_BETA],
            fallbacks: "default",
          })
        : await this.client.messages.create(body);
    } catch (err) {
      if (FATAL_ERRORS.some((cls) => err instanceof cls)) throw err;
      // Transient (rate limit, overload, network) after the SDK's own retries:
      // record it as a failed answer and keep going.
      return this._result({
        output: "",
        latencyMs: Date.now() - start,
        error: err instanceof Error ? err.message : String(err),
      });
    }
    const latencyMs = Date.now() - start;

    const usage = response.usage ?? {};
    const inputTokens =
      (usage.input_tokens ?? 0) +
      (usage.cache_creation_input_tokens ?? 0) +
      (usage.cache_read_input_tokens ?? 0);
    const outputTokens = usage.output_tokens ?? 0;
    // A server-side fallback may have served the request; price it by the
    // model that answered when we know its price.
    const servedBy = response.model && priceFor(response.model) ? response.model : this.model;
    const cost = costUsd(servedBy, inputTokens, outputTokens);

    let output;
    let refusal;
    if (response.stop_reason === "refusal") {
      output = REFUSED_OUTPUT;
      refusal = { model: response.model ?? this.model, category: response.stop_details?.category ?? null };
      this.refusals.push(refusal);
    } else {
      output = (response.content ?? [])
        .filter((block) => block.type === "text")
        .map((block) => block.text)
        .join("");
    }

    return this._result({ output, latencyMs, inputTokens, outputTokens, costUsd: cost, refusal });
  }

  _result({ output, latencyMs, inputTokens = 0, outputTokens = 0, costUsd: cost = 0, error, refusal }) {
    this.totals.calls += 1;
    this.totals.inputTokens += inputTokens;
    this.totals.outputTokens += outputTokens;
    this.totals.costUsd += cost;
    const result = {
      provider: this.name,
      model: this.model,
      output,
      latencyMs,
      inputTokens,
      outputTokens,
      costUsd: cost,
    };
    if (error) result.error = error;
    if (refusal) result.refusal = refusal;
    return result;
  }
}
