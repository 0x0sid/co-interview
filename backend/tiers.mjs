// Answer models and Pro capability flags (release 1.5).
//
// Owner decisions (2026-12-10, revised 2026-12-11):
// - **Model names come only from the environment.** `MODEL_FREE` is the model free answers use; unset,
//   it is the configured profile's answer model (today `deepseek/deepseek-v4.1-flash` on the "smart"
//   profile), so deploying this changes nothing for free users. `MODEL_PRO` is the smarter model for Pro.
//   `MODEL_BUDGET` is the cheapest model, used for free Generate once the soft daily budget is reached;
//   unset, it is the configured fallback model. No model name is invented here.
// - **No claim without the feature.** With `MODEL_PRO` unset — or set to something the verified registry
//   (capabilities.mjs) does not know, or to the free model — Pro uses the free model and
//   `smarter_model` is false, so the app's paywall does not advertise "Smarter answers".
// - **Every new Pro feature has its own flag**, off unless switched on, so each can be turned off from
//   Fly without a release: FEATURE_QUESTION_REPAIR, FEATURE_FIX_ANSWER, FEATURE_STEER, FEATURE_ASK_NEXT.
//   FEATURE_WEB_SEARCH is accepted but stays false in this build: there is no search provider, and a
//   capability is reported true only when it is usable.
// - **Fallback.** The smarter model falls back to the free model before any text, for every feature.
// - **Zero data retention for Pro (owner, 2026-12-12).** `MODEL_PRO_ZDR` (on unless set to 0) sends
//   OpenRouter `zdr: true` on every Pro call — the smarter model, its free-model fallback, the free model
//   used past a cap or for images — so only routes that neither train on nor keep the text can serve it
//   (`data_collection: "deny"`, already the default for every call, covers training). A
//   `MODEL_PRO_PROVIDER_ORDER` naming a route the registry does not mark `zdr` is refused (Pro then
//   uses the free model and `smarter_model` is false). Free calls are unchanged.
//
// Caps and spend protection are in limits.mjs. (The 2026-12-10 per-installation smart counter and the
// Follow-up drill flag were replaced by these on 2026-12-11.)

import { ConfigurationError, resolveConfig } from "./config.mjs";
import { routeCapability } from "./capabilities.mjs";

/** Routes in `order` that the registry does not mark as zero data retention for `modelID`. */
function nonZdrRoutes(modelID, order) {
  return order.filter((slug) => routeCapability(modelID, slug)?.zdr !== true);
}

const on = (value) => ["1", "true", "yes", "on"].includes(String(value ?? "").trim().toLowerCase());

/** Reads the tier settings. Pure: no validation of model names happens here. */
export function tierSettingsFromEnv(env = process.env) {
  return {
    modelFree: (env.MODEL_FREE ?? "").trim() || null,
    modelPro: (env.MODEL_PRO ?? "").trim() || null,
    modelBudget: (env.MODEL_BUDGET ?? "").trim() || null,
    // Routes for the Pro model, in preference order (OpenRouter slugs). Empty = any route.
    modelProOrder: String(env.MODEL_PRO_PROVIDER_ORDER ?? "").split(",").map((s) => s.trim()).filter(Boolean),
    // Zero data retention for every Pro call: on unless explicitly switched off.
    modelProZdr: String(env.MODEL_PRO_ZDR ?? "").trim() === "" ? true : on(env.MODEL_PRO_ZDR),
    features: {
      question_repair: on(env.FEATURE_QUESTION_REPAIR),
      fix_answer: on(env.FEATURE_FIX_ANSWER),
      steer: on(env.FEATURE_STEER),
      ask_next: on(env.FEATURE_ASK_NEXT),
      web_search: on(env.FEATURE_WEB_SEARCH),
    },
  };
}

/** A variant of `base` answering with `modelID`; its routes do not carry over from another model. */
function withAnswerModel(operator, base, modelID, order, extra = {}) {
  return resolveConfig({
    operator: { ...operator, text_provider: base.text_provider, answer_model_id: modelID, answer_provider_order: order, ...extra },
  });
}

/**
 * Resolves the answer configurations from the operator's base configuration.
 *
 * Returns `{ free, pro, budget, smarterModel, proProblem, budgetProblem }`. `pro` is null (and
 * `smarterModel` false) when no usable Pro model is configured, with `proProblem` saying why — an operator
 * error is reported, not thrown, so a mistyped `MODEL_PRO` can never take the free service down with it.
 * A `MODEL_FREE` the registry does not know **is** thrown: every answer depends on it.
 */
export function resolveTiers({ operator = {}, settings }) {
  const base = resolveConfig({ operator });
  let free = base;
  if (settings.modelFree && settings.modelFree !== base.answer_model_id) {
    free = withAnswerModel(operator, base, settings.modelFree, operator.answer_provider_order ?? []);
  }

  // The cheapest model, for free Generate past the soft budget. Defaults to the configured fallback.
  let budget = free, budgetProblem = null;
  const budgetModel = settings.modelBudget ?? free.fallback_model_id;
  if (budgetModel && budgetModel !== free.answer_model_id) {
    try {
      const order = budgetModel === free.fallback_model_id ? free.fallback_provider_order : [];
      budget = withAnswerModel(operator, free, budgetModel, order, { fallback_model_id: free.answer_model_id, fallback_provider_order: free.answer_provider_order });
    } catch (error) {
      if (!(error instanceof ConfigurationError)) throw error;
      budget = free;
      budgetProblem = error.message;
    }
  }

  // The free model as Pro uses it: past a cap, for images the Pro model cannot read, as the Pro
  // model's fallback, and for Pro calls while MODEL_PRO is unset. With zero retention on, its own
  // fallback (e.g. Gemini, which has no zero-retention route) is not used: it falls back to itself.
  let proFree = free, proFreeProblem = null;
  if (settings.modelProZdr) {
    const bad = nonZdrRoutes(free.answer_model_id, free.answer_provider_order ?? []);
    try {
      if (bad.length) throw new ConfigurationError(`the free model's routes ${bad.join(", ")} are not zero data retention`);
      proFree = withAnswerModel(operator, free, free.answer_model_id, free.answer_provider_order ?? [], {
        zdr: true, fallback_model_id: free.answer_model_id, fallback_provider_order: free.answer_provider_order ?? [],
      });
    } catch (error) {
      if (!(error instanceof ConfigurationError)) throw error;
      proFree = free;
      proFreeProblem = error.message;
    }
  }

  const result = { free, budget, budgetProblem, proFree, proFreeProblem, pro: null, smarterModel: false, proProblem: null };
  if (!settings.modelPro) return { ...result, proProblem: "MODEL_PRO is not set" };
  if (settings.modelPro === free.answer_model_id) return { ...result, proProblem: "MODEL_PRO is the same model as MODEL_FREE" };
  try {
    if (settings.modelProZdr) {
      const bad = nonZdrRoutes(settings.modelPro, settings.modelProOrder);
      if (bad.length) {
        throw new ConfigurationError(
          `MODEL_PRO_PROVIDER_ORDER contains ${bad.join(", ")}, not a zero-data-retention route for ${settings.modelPro} ` +
          "(or not a route at all). Use routes marked zdr in capabilities.mjs, or set MODEL_PRO_ZDR=0."
        );
      }
      if (proFreeProblem) throw new ConfigurationError(`zero data retention: ${proFreeProblem}`);
    }
    const pro = withAnswerModel(operator, free, settings.modelPro, settings.modelProOrder, {
      // If the smarter model fails before any text, the answer still arrives — from the free model.
      fallback_model_id: free.answer_model_id,
      fallback_provider_order: free.answer_provider_order,
      ...(settings.modelProZdr ? { zdr: true } : {}),
    });
    return { ...result, pro, smarterModel: true };
  } catch (error) {
    if (!(error instanceof ConfigurationError)) throw error;
    return { ...result, proProblem: error.message };
  }
}

/**
 * The capabilities `/v1/access` reports. Each is true only when usable now. `webSearchProvider` is
 * false in this build: there is no provider, so `web_search` is never true.
 */
export function capabilitiesFor(tiers, settings, { webSearchProvider = false } = {}) {
  return {
    smarter_model: tiers.smarterModel,
    question_repair: settings.features.question_repair,
    fix_answer: settings.features.fix_answer,
    steer: settings.features.steer,
    ask_next: settings.features.ask_next,
    web_search: settings.features.web_search && webSearchProvider,
  };
}
