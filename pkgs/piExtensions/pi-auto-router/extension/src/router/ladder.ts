/**
 * FUNCTIONAL CORE — no I/O.
 *
 * The rung ladders: for each family, one fixed `(model, effort)` pair per
 * difficulty level, chosen from the Pareto frontier of capability against cost
 * per task on the Artificial Analysis Intelligence Index v5.1.1 — and their
 * resolution against the models actually available in this session.
 *
 * The classifier only ever emits a `Level`. Turning that into a model and an
 * effort is a separate, testable step because the two concerns change at
 * different rates: the level vocabulary is stable, while the frontier shifts
 * every time a model ships.
 *
 * Resolution rules:
 *   - Each rung pins a normalized model id; matching is anchored equality on
 *     the normalized catalogue id (see `normalizeModelId`), so dated ids
 *     resolve without an exact catalog pin.
 *   - A level whose model is unavailable degrades to another level — cheaper
 *     levels first — taking *that* level's rung, model and effort together. A
 *     rung is a pair; its effort is never grafted onto a different model.
 */

import type { Effort, Family, Level, ResolvedTarget, Rung } from "./types.ts";
import { EFFORTS, LEVELS } from "./types.ts";

/** The minimum a candidate model must look like to be matched. */
export interface AvailableModel {
  readonly provider: string;
  readonly id: string;
  /** Optional friendlier name; falls back to `id`. */
  readonly name?: string;
}

/**
 * The Claude ladder: Haiku 5.5 at the bottom, then Sonnet 5.6, then Opus 5.6.
 *
 * Numbers are AA Intelligence Index v5.1.1 (not comparable with v5.0.1).
 *
 * `trivial` is Haiku 5.5 `low`, not `medium` (22.1, $0.463): `medium` costs 83%
 * of Sonnet 5.6 `low` for half the score. Haiku `high` and above are dominated
 * by Sonnet 5.6 `low`.
 *
 * Opus 5.6 takes everything from `complex` up, so escalating there changes only
 * the effort and keeps the prompt cache. It dominates Fable 5.2 at every
 * effort: Opus `low` beats Fable `high` (58.1, $11.00), and Opus `xhigh` beats
 * Fable `max` (61.9, $32.67).
 *
 * Skipped although on the frontier:
 *   - Sonnet `high` (54.2, $1.425): Opus `low` is +4.5 for $0.02 more, and faster.
 *   - Opus `medium` (58.9, $1.622): +0.2 over `low` for 1.12x the cost.
 *   - Opus `xhigh` (62.1, $3.477): +0.9 over `high` for 1.6x, while `max` is a
 *     real step (+4.0), at about what Fable `high` cost here.
 * Sonnet `xhigh` and `max` are dominated by Opus.
 *
 * Haiku 5.5 is also the Claude classifier (the `trivial` rung). Sent with no
 * reasoning option, pi-ai's anthropic-messages api turns its adaptive thinking
 * off (`thinking: {type: "disabled"}`), so the classifier tool can still be
 * forced. Sonnet 5.6 and Opus 5.6 allow neither (see `rejectsForcedToolChoice`).
 */
const CLAUDE_RUNGS: Readonly<Record<Level, Rung>> = {
  trivial: { model: "claude-haiku-5-5", effort: "low", benchmark: { index: 17.2, costPerTask: 0.184 } },
  simple: { model: "claude-sonnet-5-6", effort: "low", benchmark: { index: 45.9, costPerTask: 0.556 } },
  moderate: { model: "claude-sonnet-5-6", effort: "medium", benchmark: { index: 49.1, costPerTask: 0.741 } },
  complex: { model: "claude-opus-5-6", effort: "low", benchmark: { index: 58.7, costPerTask: 1.443 } },
  hard: { model: "claude-opus-5-6", effort: "high", benchmark: { index: 61.2, costPerTask: 2.198 } },
  extreme: { model: "claude-opus-5-6", effort: "max", benchmark: { index: 65.2, costPerTask: 11.536 } },
};

/**
 * The GPT ladder: GPT-6.1 Terra at the bottom, GPT-6.2 Sol through the
 * middle, GPT-6.3 Astra on top.
 *
 * Numbers are AA Intelligence Index v5.1.1 (not comparable with v5.0.1). Terra
 * `low` beats Luna at `high`, `xhigh` and `max`, and holds `trivial`.
 *
 * GPT-6.2 Sol takes `simple` to `hard`, so escalating among them changes only
 * the effort and keeps the prompt cache. Sol `low` is +2.2 over Terra `medium`
 * (33.7, $0.204) for 1.08x the cost, in less time. `hard` is Sol `max`, not
 * `xhigh` (51.8, $0.733), which is only +0.7 over `high` and lower on
 * Terminal-Bench 4.1 (55.1% vs 58.1%), while `max` is a real step (60.1%).
 * Astra `medium` (53.7, $1.205) ties `max` in under a third of the time, but is
 * just off the frontier and would switch models.
 *
 * GPT-6.3 Astra `xhigh` takes `extreme` from GPT-6.2 Astra, which AA marks as
 * deprecated in favour of 6.3 and publishes no v5.1.1 cost for. Astra `high`
 * (57.6, $2.393) and `max` (61.5, $8.705) are also on the frontier; `max` is
 * skipped as +2.6 over `xhigh` for 2.6x the cost and twice the time.
 *
 * The `openai-codex` provider declares `low` to `max` for every model here, and
 * pi sends it as `reasoning.effort`, so every rung's effort reaches the model.
 */
const GPT_RUNGS: Readonly<Record<Level, Rung>> = {
  trivial: { model: "gpt-6.1-terra", effort: "low", benchmark: { index: 25.0, costPerTask: 0.078 } },
  simple: { model: "gpt-6.2-sol", effort: "low", benchmark: { index: 35.9, costPerTask: 0.22 } },
  moderate: { model: "gpt-6.2-sol", effort: "medium", benchmark: { index: 47.9, costPerTask: 0.474 } },
  complex: { model: "gpt-6.2-sol", effort: "high", benchmark: { index: 51.1, costPerTask: 0.648 } },
  hard: { model: "gpt-6.2-sol", effort: "max", benchmark: { index: 53.8, costPerTask: 1.142 } },
  extreme: { model: "gpt-6.3-astra", effort: "xhigh", benchmark: { index: 58.9, costPerTask: 3.376 } },
};

/** A family's rungs, one per level. */
export function laddersFor(family: Family): Readonly<Record<Level, Rung>> {
  return family === "gpt" ? GPT_RUNGS : CLAUDE_RUNGS;
}

export function rungFor(family: Family, level: Level): Rung {
  return laddersFor(family)[level];
}

/**
 * How many times a `moderate` route's cost per task a level costs, rounded to
 * one decimal. Stated in the spend confirmation, so the user is agreeing to a
 * number rather than to "premium".
 */
export function costMultiple(family: Family, level: Level): number {
  const ladder = laddersFor(family);
  return Math.round((ladder[level].benchmark.costPerTask / ladder.moderate.benchmark.costPerTask) * 10) / 10;
}

/**
 * Reduce a catalogue id to the bare model name: lower-cased, without the date
 * suffix Anthropic puts on pinned snapshots.
 *
 *   claude-haiku-4-5-20251001  ->  claude-haiku-4-5
 *   gpt-5.6-sol                ->  gpt-5.6-sol
 *
 * This is the single definition of "same model", used for both matching and
 * display, so the two cannot drift apart.
 */
export function normalizeModelId(id: string): string {
  return id.toLowerCase().replace(/-\d{8}$/, "");
}

/**
 * Is this model the pinned model?
 *
 * Anchored equality on the normalized id, not a substring test. Substring
 * matching made `claude-fable-5` satisfy a `claude-fable-5-1` pin, and would
 * equally accept `claude-opus-50` for a `claude-opus-5` pin — so a pin was not
 * really a pin. Requiring equality means a new version, major or minor, stops
 * resolving and gets bumped deliberately instead of being adopted silently
 * mid-session.
 */
function matches(model: AvailableModel, candidate: string): boolean {
  return normalizeModelId(model.id) === candidate.toLowerCase();
}

/**
 * Human-readable name for the routing record and diagnostics.
 *
 * Prefers an explicit catalogue name, else the normalized id.
 */
export function displayLabel(model: AvailableModel): string {
  if (model.name && model.name.trim() !== "") return model.name;
  return normalizeModelId(model.id);
}

function toTarget(level: Level, rung: Rung, model: AvailableModel): ResolvedTarget {
  return { level, provider: model.provider, modelId: model.id, label: displayLabel(model), effort: rung.effort };
}

/** Resolve one level, without the degradation fallback. */
export function resolveLevelStrict(
  level: Level,
  family: Family,
  available: readonly AvailableModel[],
): ResolvedTarget | undefined {
  const rung = rungFor(family, level);
  const hit = available.find((model) => matches(model, rung.model));
  return hit ? toTarget(level, rung, hit) : undefined;
}

/**
 * Resolve a level, degrading to another level that does resolve.
 *
 * **Cheaper levels are exhausted before any pricier one is considered**, so a
 * missing model can never make a route cost more than the one requested unless
 * nothing cheaper exists at all. The resolved target reports the level actually
 * used, so the routing record can be honest that it substituted.
 *
 * Returns undefined only when no rung for the family matches anything available,
 * which is the signal that the ladder is unreachable (not signed in).
 */
export function resolveLevel(
  level: Level,
  family: Family,
  available: readonly AvailableModel[],
): ResolvedTarget | undefined {
  for (const step of degradationOrder(level)) {
    const found = resolveLevelStrict(step, family, available);
    if (found) return found;
  }
  return undefined;
}

/**
 * The levels to try, in order: the requested one, then every cheaper level from
 * nearest down, then every pricier level from nearest up.
 */
export function degradationOrder(level: Level): readonly Level[] {
  const index = LEVELS.indexOf(level);
  return [level, ...LEVELS.slice(0, index).reverse(), ...LEVELS.slice(index + 1)];
}

// ─── The classifier's model ───────────────────────────────────────────────────

/** Where a classification runs. */
export interface ClassifierTarget {
  readonly provider: string;
  readonly modelId: string;
  readonly label: string;
}

/**
 * The model that runs the classifier: the family's `trivial` rung (Haiku 5.5
 * for Claude, GPT-6.1 Terra for GPT), degrading cheaper-first like any other
 * level — so a classifier call can never land on an expensive model and cost
 * more than the turn it is trying to optimise.
 *
 * Each family classifies on its own provider. A shared classifier would mean a
 * prompt typed into `openai-codex/auto-gpt` is sent to Anthropic (or the other
 * way round), and would need both logins to work.
 */
export function resolveClassifierModel(family: Family, available: readonly AvailableModel[]): ClassifierTarget | undefined {
  const rung = resolveLevel("trivial", family, available);
  return rung && { provider: rung.provider, modelId: rung.modelId, label: rung.label };
}

// ─── Effort capability ────────────────────────────────────────────────────

/**
 * The effort levels a model actually supports.
 *
 * This is not cosmetic. Support genuinely varies across the catalogue:
 *
 *   claude-haiku-5-5    off, low → max      (`minimal` disabled)
 *   claude-sonnet-5-6   low → max           (`off` and `minimal` disabled)
 *   claude-opus-5-6     low → max           (`off` and `minimal` disabled)
 *   gpt-6.1-terra       off → max
 *   gpt-6.2-sol         minimal → max       (`off` disabled; `minimal` sent as `low`)
 *   gpt-6.3-astra       minimal → max       (`off` disabled; `minimal` sent as `low`)
 *
 * Applying an unsupported level is worse than merely useless: pi's
 * `clampThinkingLevel` silently walks the request to the nearest supported
 * level, so the routing record would promise one level while the request ran at
 * another. Clamping up front keeps the announced and applied levels identical. Every
 * rung's effort is declared by its model today, so this is a safety net.
 *
 * `levels` is the model's declared support (pi-ai's `getSupportedThinkingLevels`
 * output); it is passed in rather than computed here to keep this module free of
 * pi-ai imports and trivially testable.
 */
export function supportedEfforts(levels: readonly string[]): readonly Effort[] {
  const declared = new Set(levels);
  const usable = EFFORTS.filter((effort) => declared.has(effort));
  // A non-reasoning model reports only ["off"], and a model whose declaration we
  // cannot read at all should still be routable: fall back to the one level
  // every model can honour rather than offering an empty list.
  return usable.length > 0 ? usable : ["off"];
}

/**
 * Coerce a requested effort onto the nearest level a model supports.
 *
 * Mirrors pi-ai's clamp direction deliberately — prefer stepping *up* to the
 * next supported level, then fall back to stepping down — so that what the
 * router displays is what pi will actually apply. Diverging here would
 * reintroduce exactly the silent mismatch this function exists to prevent.
 */
export function clampEffort(requested: Effort, supported: readonly Effort[]): Effort {
  if (supported.includes(requested)) return requested;
  const index = EFFORTS.indexOf(requested);
  for (let i = index + 1; i < EFFORTS.length; i++) {
    const candidate = EFFORTS[i];
    if (supported.includes(candidate)) return candidate;
  }
  for (let i = index - 1; i >= 0; i--) {
    const candidate = EFFORTS[i];
    if (supported.includes(candidate)) return candidate;
  }
  return supported[0] ?? "off";
}
