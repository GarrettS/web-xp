# Code Guidelines 

This is Web XP’s code doctrine for humans and agents, supported by interpretive context, examples, and rationale in `code-philosophy.md`.

These rules draw on Google’s [JavaScript](https://google.github.io/styleguide/jsguide.html) and [HTML/CSS](https://google.github.io/styleguide/htmlcssguide.html) style guides, comp.lang.javascript
[Code Guidelines](https://web.archive.org/web/20240805191807/http://jibbering.com/faq/notes/code-guidelines/).

---

## Design Principles

### Fail-Safe

**No uncaught errors. No silent failure paths. Every failure must resolve to a defined safe outcome.**

#### User-initiated vs. Background

- **User-initiated** — the user clicked Save, submitted a form, requested data. Failure must be visible.
- **Background enhancement** — UX improvement not required for user's current task. Don't alert user with background failure noise; explain the silent failure in a code-comment. Examples: eager state persistence or data preloads to enhance future interaction. This is often preferable to polyfills, which add code that soon becomes obsolete.

**Runtime vs User errors:**

- **Runtime failures** — network errors, parse failures, storage quota exceeded, missing resources. Catch at the source. Do not let upstream failures cascade into downstream reference errors.
- **User errors** — invalid input, out-of-range values, malformed data. Validate, give clear feedback, and do not proceed with bad data.

**Messages are shared vocabulary.** Use plain, specific, [ubiquitous](#ubiquitous-language) language in error messages. Distinguish failure cases so users understand what happened, and so the team can assess and fix reported errors.

- **User outcome** — what went wrong, in the app's language. MUST be shown.
- **Diagnostic label** — short precise error name, for accurate troubleshooting. MAY follow the user outcome with non-sensitive context such as a filename. Caught errors SHOULD use failed operation + [`error.name`](https://developer.mozilla.org/en-US/docs/Web/JavaScript/Reference/Global_Objects/Error/name) or [`DOMException.name`](https://developer.mozilla.org/en-US/docs/Web/API/DOMException/name).
- **Raw detail** — raw `error.message`, stack trace, object dumps, or URLs. MUST NOT be shown by default.
- **Secrets** — passwords, tokens, keys, and credentials. MUST NOT be shown.

Do not add error-handling abstraction the handler does not need.

#### Violations

**Uncaught runtime failure**

**Wrong** (no error path):

```javascript
localStorage.setItem(key, JSON.stringify(data));
```

**Code smell:** fallible runtime operation with no error path.

- Error propagates and breaks control flow.
- App may continue from a broken state or stop before defining a safe outcome.

**Undifferentiated error handling**

**Wrong** (catch-all):

```javascript
try {
  localStorage.setItem(key, JSON.stringify(data));
} catch (e) {
  showError("Could not save.");
}
```

**Code smell:** one `catch` covering operations with different safe outcomes.

- Generic message: user can't act on it, support can't help, QA can't triage.
- Distinct failure modes (`JSON.stringify`, `setItem`) collapsed into one outcome.

**Right**:

```javascript
let serialized;
try {
  serialized = JSON.stringify(data);
} catch (serializeError) {
  showError(
    "Couldn't save flashcard: data could not be serialized: "
      + serializeError.name);
  return;
}
try {
  localStorage.setItem(key, serialized);
} catch (storageWriteError) {
  showError(
    "Couldn't save flashcard to browser storage: " + storageWriteError.name);
}
```

**Missing HTTP error differentiation**

**Wrong:**

```javascript
let response;
try {
  response = await fetch(url);
} catch (networkError) {
  showError("Network error — could not reach server.");
  return;
}
showMessage("Loaded.");
```

**Pattern:** `\bfetch\(` — verify `response.ok` is checked before the success path.

**Right**:

```javascript
let response;
try {
  response = await fetch(url);
} catch (networkError) {
  showError("Network error — could not reach server.");
  return;
}
if (!response.ok) {
  showError("Server returned " + response.status + ".");
  return;
}
```

**Empty catch, no comment**

**Wrong:**

```javascript
catch (e) {}
```

**Pattern:** `catch\s*\(\w*\)\s*\{\s*\}`

Suppressed error with no explanation. Indistinguishable from a bug. Next developer adds handling that may alert the user about a background failure they never needed to see.

**Right:**

```javascript
catch (anyError) {
  // Background save — not user-initiated.
  // App functions without persistence; user loses streak data only.
}
```

#### Exceptions

- **Empty catch**: background operation with a degradation comment explaining what the user loses.
- **Handled elsewhere**: delegated to a caller or callee that distinguishes error types.
- **Raw detail**: may appear only behind explicit disclosure such as `<details>`, and only when sanitized, bounded, and useful.

#### Related Rules / Related Sections

[[related rules / related sections]]

### Ubiquitous Language

#### Governing Statement

Use the app domain’s language across the user interface, identifiers, class names, selectors, filenames, methods, DOM IDs, JSON keys, PRD/spec language, tests, and related documentation. If the user says "concept map," the code says `conceptMap` — not `cmap`, `graph`, or `diagram`. If the authoritative domain reference uses an abbreviation, the data may store it and the UI expands it at render time. Use domain abbreviations, not programmer shorthand.

#### Core Distinctions

This principle unifies:
- **Identifier naming** — materially accurate names from the domain
- **CSS selectors** — semantic names from the domain
- **Shared Key** — module-owned prefixes and IDs that name the domain concept
- **Module Cohesion** — file names that describe the domain responsibility

#### Violations

Mismatch between domain language and code language is a defect. It inserts a translation layer into reading, debugging, and maintenance, increasing the chance that the developer's mental model drifts from the actual system. Features must be discoverable by searching for the same words the user, PRD, and authoritative domain reference use.

#### Reference Examples

- **[Good Names](code-philosophy.md#good-names)** — examples and interpretive guidance on material-accuracy naming and grepability.
- **[Shared Key: Why IDs Are the Architecture](code-philosophy.md#shared-key-why-ids-are-the-architecture)** — examples of domain naming carried across IDs, dispatch, and data keys.

#### Related Rules / Related Sections

- **[Shared Key](#shared-key)** — use the same domain terms in data keys, DOM IDs, and lookups.
- **[Module Cohesion](#module-cohesion)** — use domain terms in module names and file names.
- **[Good Names](code-philosophy.md#good-names)** — interpretive guidance on material-accuracy naming and grepability.
- **[Precise Terminology](#precise-terminology)** — a name must be correct for what the construct is; consistency does not override correctness.

### Precise Terminology

#### Governing Statement

Use established platform and domain meanings when reasoning about code, planning changes, naming constructs, and explaining behavior. Identify the actual construct and its domain role before choosing a term, and base what follows on that identification. Do not reserve or ban words by tag: `row` names a table row, a grid row, or a database row — use the established meaning of whichever construct is in hand.

#### Two Vocabularies

Correct names draw from the right vocabulary, used accurately:

- **Platform terms** — the established term for the actual construct in context. An `<input>` is an input or form control, not a "cell"; a form field is not a "row". Borrowing table terms (`row`, `cell`) for form constructs misnames them.
- **Domain language** — the source for names, classes, and identifiers (see [Ubiquitous Language](#ubiquitous-language)).

The platform term identifies the construct; the domain term names the instance. Neither substitutes for the other, and a class takes the domain name, never a borrowed platform term (`.cell` on an input, `.row` on a `<div>`). (See also: [Selector Redundancy](#selector-redundancy))

#### Correctness Over Inherited Consistency

Terms learned from other code, documentation, or prior work are still wrong when they misname the construct. Surrounding code that calls a `<div>` a "row" does not make it one. [Ubiquitous Language](#ubiquitous-language) governs consistency with the project's vocabulary; this rule governs correctness, and correctness wins — a consistently-used wrong term is still wrong.

#### Scope and Enforcement

Identification happens in reasoning, before naming or explanation, and stays internal; surface it only to disambiguate. Resolve uncertainty about the construct before making claims that depend upon it.

### Module Cohesion

Each module owns one concept. Name the module after what it does: `quiz.js`, `flashcards.js`, `navigation.js`. If the name could apply to any project instead of this one, it is a junk drawer — `utils.js`, `helpers.js`, `tools.js`, `misc.js`, `common.js` are common examples. For any function that fits into no existing module, create a new module with a specific name. When a module grows to cover multiple concerns, split it.

### Stylesheet Cohesion

Each CSS file owns one concept — a feature domain (`client-record.css`, `workout-program.css`), a structural concern (`layout.css`, `nav.css`), or a reusable widget (`lightbox.css`) — and holds only that concept. If the name could apply to any project — `styles.css`, `common.css`, `main.css` — it is the CSS junk drawer, the same as `utils.js`. For any selector block that fits no existing stylesheet, create a new one with a specific name; when a stylesheet covers more than its one concept, split it. Each selector block belongs in the file that owns its concept, not in whatever stylesheet is already loaded: rules placed in a file that does not own them are misplaced even when they render correctly, and the next rule for that concept gets dropped in beside them until the file becomes a catch-all.

### Touched-Construct Ownership

When modifying a construct — a function, a component, a selector block — bring that construct into conformance with this standard, not only the lines you changed. Editing a construct makes you responsible for it, so a changed line left inside a nonconforming function is a half-corrected function. Scope this to the construct you touched: a one-line edit does not oblige you to rework the rest of the file, and constructs you did not touch remain out of scope for the change. Keep the cleanup safe and proportionate — a rename, an extraction, a dead branch; when a construct needs more than that, file a separate issue and keep the diff focused instead of enlarging it.

For constructs that share a base with others — shared CSS classes, a common helper — extract the shared base into the module or file that owns it (create one only if none owns it). Apply it to the constructs in the current change, and leave the rest to move onto it later.

Record that deferred work in the separate issue. It clears when you next touch those constructs, or in a refactor pass. Refactor passes find only what the issues record; unrecorded deferrals are indistinguishable from finished code.

### Minimize Traversal Scope

Do not search a broader part of the DOM than the task requires. When the element, ancestor, or key is already known, address it directly instead of scanning. When search is necessary, constrain it to the smallest subtree or event path that can contain the answer.

- **[Active Object](#active-object)** — the element is known; address it directly.
- **[Event Delegation](#event-delegation)** — the ancestor is known; resolve within the event path.
- **[Shared Key](#shared-key)** — the key is known; look up by ID, not by query.
- **[Semantic Markup](#semantic-markup)** — let HTML and CSS own the behavior before adding JS structure or state.

### Say More with Less

Elements, attributes, ARIA roles, and CSS features already express structure, state, and behavior. Use classes, wrappers, or scripts only for what they do not, and remove code that duplicates what the markup already provides — redundant nodes, classes the element implies, loops a selector replaces — but only when nothing needed goes with it: a behavior, an accessible name, a distinction between cases. Keep or add code that makes a requirement explicit. See [Semantic Markup](#semantic-markup), [Selector Redundancy](#selector-redundancy), and [Extract Shared Logic](#extract-shared-logic).

### Semantic Markup

If the application is manually rendering, tracking, or syncing what an HTML element, attribute, or CSS feature already provides, the synchronization layer is the bug. Pick the element, attribute, or CSS feature that owns the behavior before writing code that would reproduce it.

Examples:
- `<form>` with `.reset()` instead of looping through inputs to clear them manually
- `<fieldset disabled>` instead of looping through controls to set `disabled` on each
- `<fieldset>` to group related controls, instead of a `<div>`
- `inert` on a subtree instead of looping descendants to set `tabindex`, `pointer-events`, or `aria-hidden`
- `<button type="button">` instead of `<button>` with `preventDefault` to avoid submission
- `<details>` + `<summary>` instead of a `div` with JS toggle state
- `<ol>` + `<li>` instead of manual numbering spans
- `:focus-within` instead of JS focus bookkeeping

As a corollary, semantic structures usually reduce DOM size, parsing cost, and traversal scope. Fewer nodes is a result of choosing the right element, not the rule itself. When no HTML element owns the structure, see [Template and cloneNode](#template-and-clonenode).

**Scrutinize JavaScript attached to form controls.** When a native form element, attribute, method, or event performs the behavior, use it instead of recreating it — a `<form>` with `requestSubmit()` and the `submit` event for submission, the `change`/`input` events for value changes, the constraint attributes (`required`, `pattern`, `type`, `min`/`max`/`step`, `minlength`/`maxlength`) with `setCustomValidity()` and the `invalid` event for validation, and so on. Flag controls with `control.form === null` and let the review decide whether a form would replace the JavaScript; a hand-written check duplicating a supported native constraint is the validation trigger.

**Native checkboxes and radio buttons own selection state.** Use `<input type="checkbox">` for independent on/off values and `<input type="radio">` for mutually exclusive choices. Radio buttons that share a `name` (`name="intensity"` on each option) form one group, so the browser enforces the single choice and submits it under that key. Do not recreate this with buttons, classes, and ARIA.

### Directory Structure

Separate app code from dev tools. App code lives in designated directories by type (scripts, styles, data, assets). Dev tools live in their own directory, not mixed with app code. The project root contains only files that must be there (entry HTML, files with browser scope constraints) and project documentation.

### Progressive Enhancement

Use progressive enhancement sparingly, and generally avoid polyfills. Degrade gracefully; don't try hamfisted approaches to force it to work in all browsers.

### Asset Manifests

When code enumerates assets the browser must fetch — service worker precache lists, `<link rel=preload>`, web app manifest `icons[]` — every entry must correspond to a runtime use, and every runtime asset the manifest is supposed to cover must be listed. Stale entries cause real failures: a precached asset whose source was removed will be served from cache by the fetch handler until the next service worker activation; a missing entry hits the network when the app expected an offline-ready response. Update manifests in the same commit as the asset change.

### Design Tokens

**Repeated values are named once.** When a CSS value — color, duration, shadow, spacing step, font stack — appears in more than one rule, define it as a custom property on `:root`. Reference the token everywhere; never hardcode the raw value outside `:root`.

This is the CSS form of "no magic numbers." A hardcoded `0.12s` in twelve files is twelve places to update and twelve chances to drift. A token `--dur-fast: 120ms` is one.

**Name tokens by role, not by value.** Use a tiered scale that communicates intent: `--dur-fast` / `--dur-normal`, `--box-shadow-sm` / `--box-shadow-md`. The name describes where the token sits on a severity or size axis. The concrete value can change without renaming, and a reader understands the intent without inspecting the value.

❌ Named by value — the name becomes a lie when the value changes:
```css
--shadow-2px: 0 2px 6px rgba(0, 0, 0, 0.15);
--duration-120: 120ms;
```

✅ Named by role — stable across value changes:
```css
--box-shadow-sm: 0 0.05rem 0.15rem rgba(0, 0, 0, 0.06);
--dur-fast: 120ms;
```

**Dark mode is a token concern.** Define both light and dark values for every token in the same file — light on `:root`, dark in `@media (prefers-color-scheme: dark)`. Components consume tokens; they never need their own dark-mode media query. If a component needs a dark-mode override, a token is missing.

---

## Patterns

Implementation patterns for DOM-heavy vanilla JS applications.

### Event Delegation

Attach one handler to a stable ancestor and inspect `event.target`. This scales, avoids initialization loops, and works for dynamically added elements.

Know the event target ([Minimize Traversal Scope](#minimize-traversal-scope)). Use `event.target` when the event fires on the actionable element. For events such as `dragstart` that fire on the actionable element itself, use `event.target` directly when no nested draggable descendant can be the target. When nested markup can receive the event and upward resolution is needed, use `closest()` to find the actionable ancestor. Attach the listener to the nearest common ancestor, not a distant parent. The event path defines the search space; do not expand it.

❌ Per-element listeners in a build function — accumulate on reset, create N identical closures:
```javascript
function buildList(items) {
  ul.innerHTML = "";
  items.forEach(item => {
    const li = document.createElement("li");
    li.addEventListener("click", () => handleItem(item));
    ul.appendChild(li);
  });
}
```

❌ Shared function, but still per-element — no accumulation, but N bindings for one concern:
```javascript
function buildList(items) {
  ul.innerHTML = "";
  items.forEach(item => {
    const li = document.createElement("li");
    li.addEventListener("click", itemClickHandler);
    ul.appendChild(li);
  });
}
```

✅ Delegation — one listener, attached once, handles all current and future children:
```javascript
ul.addEventListener("click", e => {
  const li = e.target.closest(".item");
  if (!li) return;

  handleItem(li);
});
```

Attach listeners once. Never place `addEventListener` in a function that can be called more than once — listeners accumulate (there is no `replaceEventListener`). Separate one-time initialization (DOM refs, listeners) from repeatable actions (reset state, re-render). `init` may call `reset`; `reset` must never call `init`.

Do not speculatively cache DOM references the code may never use. `getElementById` is a hash-table lookup — fast enough to call at point of use. Speculative caching adds a sync burden (HTML changes require updating the cache) and initialization cost for elements the user may never interact with.

### Active Object

For exclusive-active state (tabs, selections, panels): hold a reference to the currently active element. On switch, deactivate it directly, then activate the new one. Never `querySelectorAll` to scan siblings and remove a class. This is the same principle as [Minimize Traversal Scope](#minimize-traversal-scope): do not scan a set when you already have the element you need.

### Shared Key

#### Governing Statement

Use one string _key_ across associated lookups in data, DOM, and behavior.

#### Rule

When code associates an object property and a DOM element, give them a shared meaningful key, typically `id`. The same string key can address data (`data[id]`), get an element (`document.getElementById(id)`), and route actions (`CLICK_DISPATCH[id]`). One key supports multiple direct lookups and [minimizes traversal](#minimize-traversal-scope).

#### Terms

- **Shared Key** - the Web XP Pattern.
- **key** - unique semantic key that names the entity or relationship.
- **key slot** - the element-owned property or data-owned place where the key belongs.
- **direct access** - addressing data, DOM, dispatch, relationship maps, or behavior by key instead of scanning.

#### Module Ownership

A module owns the keys for the domain concept it implements. The DOM (including events), data, and behavior intermix at the module; Shared Key bridges them while each layer keeps its internals encapsulated.

Other modules consume those keys; they do not define them. Module-owned prefixes — or caller-provided IDs for widgets with multiple instances (`salon-calendar`, `deliveries-calendar`) — keep keys unique. Two elements with the same ID is a bug.

#### Legitimate Iteration

Iteration is justified for rendering, ordering, filtering, or transforming collections, not to recover one already-known entity by key.

#### Known Key

For objects with unique identifiers (SKU, CUSIP, VIN, or any other UID), use the identifier as the key.

In JSON, object property names should serve as unique keys when keyed lookup is wanted.

Use `{ [key]: object }`, not `[ { id: key, ... } ]`. Searching an array for a matching `id` is O(n), which defeats
Shared Key.

**Code Smell**

The code scans a list to recover an object whose identifier is already known.

```js
const question = QUESTIONS.find(question => question.id === questionId);
```

**Finding**

Lookup for a specific thing implemented as repeated search instead of direct access by string key.

**Trigger**

```text
.find(...) comparing an object identifier to a known identifier, or
querySelector('[data-id="..."]') / [attr="..."] selectors recovering an entity by a known key
```

**Resolution**

Do not repeat `.find(...)` if the data have identifiers. Get them as an object keyed by identifier (ask backend, if needed). If that cannot happen, such as with siloed backend/frontend ownership, transform the list once, ideally on demand.

**Preferred Shape**

```js
const question = QUESTIONS[questionId];
```

If you cannot change the data, convert it to a keyed object for repeated O(1) lookups:

```js
const QUESTIONS_BY_ID = Object.fromEntries(
  QUESTIONS.map(question => [question.id, question])
);
```

**Investigation**

- Are you looking for a specific thing?
- What uniquely identifies it?
- How can that identifying criteria be represented as a string key?
- Can that key be carried instead of recovered by search?
- Can the data source provide an object keyed by that string?

#### Relationship Scan, Composite Key

**Code Smell**

The code knows the endpoint keys but scans a relationship list to find that relationship.

```js
const link = links.find(link =>
  link.from === fromId && link.to === toId);
```

**Trigger**

```text
.find(...) comparing from/to endpoint keys
```

**Finding**

Lookup for a specific relationship is implemented as repeated search instead of direct access by string key.

**Resolution**

Use a composite key. If endpoint order should not matter, canonicalize it before lookup.

**Preferred Shape**

```js
const link = linksByPair[canonicalPairKey(fromId, toId)];
```

**Investigation**

- Are you looking for a specific relationship between two things?
- What uniquely identifies that relationship?
- Can that relationship be represented as a string key?
- Should endpoint order change the key?

#### Key Slots

Use elements and attributes that fit the context. Do not shoehorn keys into `id`. A button's `value` may carry a key more directly than an `id` suffix.

Use meaningful identifier tokens in element ids. For associated elements, use the same token with a suffix for each one's role so each id is unique, addressable, and identifiable to humans.

For JavaScript objects, the key slot is the object property key.

#### Element Key Slots

- `id` when the DOM element itself needs stable identity.
- `value` when a form-associated control carries the key for what it represents or acts on.
- `<data value>` when visible content has a machine-readable entity key.
- `name` when a form field contributes the payload key.
- `data-*` when no more specific key slot fits.

#### Native Key-Slot Review

Flag `data-*` used to carry identity, field names, actions, or state. Check whether `id`, `name`, `value`, a native attribute or property, or an existing object reference already owns that meaning. Retain `data-*` only when its purpose remains clear after that check.

#### Forced Key

**Code Smell**

A key is fabricated to fit a slot, or stored in a slot whose semantics don't match the element's role.

```html
<button type="button" id="mq-result-save-q42">Save as Flashcard</button>
```

```js
saveCard(button.id.replace('mq-result-save-', ''));
```

**Trigger**

`.id.replace(` or templated id `` `<prefix>-${key}` `` paired with dispatch routing on the prefix.

**Investigation**

- Where does the key belong — `id`, `value`, `<data value>`, `name`, or `data-*`?
- What is the element's role (DOM identity, form control, label, data carrier, payload)?

**Finding**

Either or both:

- The key is stored in a slot that does not suit the element and the key.
- The key is contrived just to force `id` through the DOM.

**Resolution**

Choose the element and key slot (property or attribute) whose meaning suits the key. Do not force the key into the wrong place just to move it through the DOM.

```html
<button type="button" value="q42">Save as Flashcard</button>
```

```js
saveCard(button.value);
```

#### Misplaced Key

**Code Smell**

Collection is represented as an array of objects, each with its key as a property (such as id). Retrieval by that key requires an O(n) scan.

```
  "causalChains": [
    { "id": "diaphragm-to-adt", "title": "...", "steps": [...] },
    { "id": "outlet-to-padt", "title": "...", "steps": [...] }
  ]
```

**Trigger**

Source data shaped as `[{ id, ... }]`, often paired with `.find(item => item.id === key)` at consumer sites.

**Investigation**

- Is the collection accessed by key, by order, or both?
- Is the data shape under app control, or externally supplied?
- Does any consumer rely on iteration order, or only on keyed lookup?

**Finding**

The collection has app-owned keys but is shaped as an array, forcing O(n) scans for keyed access.

**Resolution**

Represent the collection as an object keyed by identifier; `{ [id]: ... }`, not `[ { id: ... } ]`.

**Preferred Shape**

```
  "causalChains": {
    "diaphragm-to-adt": { "title": "...", "steps": [...] },
    "outlet-to-padt":   { "title": "...", "steps": [...] }
  }
```

#### Array Position Instead of Key

**Code Smell**

DOM ids derived from array position.

```js
chainState[ci]
el.id = `chain-${ci}`;
```

*HTML*

```html
<ul id="chain-2"></ul>
```

**Trigger**

`state[index]` paired with DOM IDs using the same index.

**Investigation**

- Is the element `id` derived from array position?
- What's the data access pattern? If the answer is "by position" or "in order", array is right and id is not needed.

**Finding**

The app key is present in the data, but state and DOM are addressed by array index instead.

**Explanation**

`ci` is array position; `id` is the app key, already in the data. The problem was using a positional stand-in for identity when the app key existed. The fix was to use the app key as the single identity across data, state, and DOM. The solution also added a Decorator with an `id` getter inside a Decorator Factory.

**Resolution**

Use the app key as the single identity. Use array position only for order.

**Preferred Shape**

```js
chainState[chain.id]
el.id = chain.id;
```

*HTML*

```html
<ul id="causal-chain-respiration"></ul>
```

**Boundary**

If the data are still `[ { id, ... } ]`, this may also be Misplaced Key.

#### Related Rules / Related Sections

- **Minimize Traversal Scope** - when the key is known, address the target directly.
- **Event Delegation** - delegated events often provide the element whose key slot resolves the key.
- **Ubiquitous Language** - keys use app/domain language, not generated or positional handles.
- **Dispatch Table** - action routing can use the same key for direct dispatch.
- **Decorator** / **Decorator Factory** - consumes Shared Key when creating or retrieving one behavior object per keyed Element/UI object.
- **Active Object** - may hold the currently active keyed element or object directly.
- **Encapsulation** - limits what crosses the Shared Key contract.

### Ancestor Class for Batch Styles

To style a group of descendants, add a class to the nearest common ancestor. Define the CSS rule as `.state-class .descendant-class`. Never loop through descendants to set `element.style`.

❌ Toggling visibility on each element:
```javascript
quizWrap.classList.add("hidden");
scoreEl.classList.add("hidden");
resultsEl.classList.remove("hidden");
```

✅ One class on the ancestor, CSS cascade w/nested rule does the rest:
```javascript
section.classList.add("showing-results");
```
```css
#section.showing-results {
  #quiz-wrap, #score { display: none; }
  #results { display: block; }
}
```

### CSS over JS for State Presentation

Use CSS for visual state changes wherever possible. Prefer `:hover`, `:focus`, `:not(.class)`, and `pointer-events` over JS event handlers (`mouseenter`/`mouseleave`) and programmatic `disabled` toggling. If CSS can express the rule, JS should not be involved.

### Extract Shared Logic

When two or more code blocks follow the same structure but differ in specific values or operations, extract the shared structure into a function parameterized by the varying parts. Pass data for values that differ; pass a function for operations that differ. This applies to DOM construction, string building, iteration — any structural duplication. The extracted function encapsulates *structure*; the caller supplies *what varies*.

Extract only when it makes the call site read better. When the same structure appears in several places, extracting makes each call site a clear call. Extracting one use on the chance it is reused does not: it adds an options object and indirection to the call site and removes no duplication. Extracting too early is a finding, the same as duplication.

Reuse the existing code, not a reimplementation of it. Before writing a helper, renderer, or data-access path, check whether one already exists and call it. Reimplementing what a vendored library or an existing module already does is duplication, even when the new code reads differently.

### Dispatch Table

When a chain of conditionals maps a value to an action, replace it with a keyed object. The table makes the mapping visible at a glance, is trivial to extend, and separates routing from logic.

❌ Conditional chain:
```javascript
if (id === "submit") handleSubmit();
else if (id === "new-session") resetSession();
else if (id === "end-session") renderResults();
else if (id === "retake-missed") retakeMissed();
```

✅ Dispatch table — pairs naturally with event delegation:
```javascript
const CLICK_DISPATCH = {
  "equiv-submit": handleSubmit,
  "equiv-new-session": resetSession,
  "equiv-end-session": renderResults,
  "equiv-retake-missed": retakeMissed
};

section.addEventListener("click", e => {
  const target = e.target.closest("[id]");
  CLICK_DISPATCH[target?.id]?.();
});
```

### Functions

Functions must do one thing. The name must clearly reflect what that thing is. Consistent return type — callers should not need to check which shape came back. Pure where possible. Three or fewer parameters; use an options object when more context is needed. Within a function, each step operates at the same level of abstraction — the body reads as a table of contents for the operation. When a chain of conditionals routes to different actions, consider a dispatch table or function redefinition.

Inline callbacks follow the same rule. The listener is routing; the function is logic.

❌ Logic buried in callback:
```javascript
el.addEventListener("click", e => {
  const target = e.target.closest(".item");
  if (!target) return;
  // ... 30 lines of processing ...
});
```

✅ Callback delegates to named function:
```javascript
el.addEventListener("click", e => {
  const target = e.target.closest(".item");
  if (!target) return;

  processItem(target);
});
```

### Decompose Conditional

When a boolean expression is complex, extract it into a named variable or function that reads as intent. The name replaces the logic, making the condition's purpose obvious at the call site.

---

## Formatting

### General

- Line length: target 80 columns, 90 maximum. Do not break a line that fits within the target. When a line must break, break at the [highest syntactic level](https://google.github.io/styleguide/jsguide.html#formatting-where-to-break) — after an operator, after a comma, or before a chained method. Continuation lines indent +4.

### HTML

- Lowercase tags, quoted attributes.
- No self-closing slash where end tag is forbidden (`<img>` not `<img />`).

### CSS

- External stylesheets only. No inline `<style>` blocks.
- One declaration per line, opening brace on selector line, one blank line between rules.
- Space after the colon in property declarations: `margin: 0` not `margin:0`.
- In CSS functions like `rgb()`, include a single space after each comma.

### JavaScript

- Semicolons explicit. Do not rely on ASI. Restricted productions (`return`, `throw`, `break`, `continue`, postfix `++`/`--`): the expression must start on the same line as the keyword. Do not add a semicolon after a function declaration, block, switch, or try/catch — a semicolon there is an empty statement.
- Use template literals for large multi-line HTML/SVG builders. Use concatenation for short one-liners.
- Arrow functions: omit the parentheses around a single parameter (`x => x.id`). Keep them for zero, multiple, and destructured parameters (`() => true`, `(a, b) => a + b`, `({ id }) => id`).

---

## Language Rules

Semantic and behavioral rules. Where these overlap with the baseline authorities, this document governs.

### HTML

- Valid markup. Code that uses malformed HTML is expecting nonstandard behavior. When a browser encounters an HTML error it performs proprietary error correction, producing a DOM that differs from what the code expects.
- Semantic elements: headings, nav, section, article — not generic divs. Nav lists, not buttons. ARIA roles where semantics fall short.
- No inline styles except those set dynamically by JS at runtime.
- No `javascript:` pseudo-protocol.
- No inline event handler attributes (`onclick`, `onchange`, etc.).

### CSS

- Separate global styles from module styles (e.g., `layout.css` with global variables, etc.; `css/<domain>.css` for each module).
- Class and id selectors must have semantic meaning. `.redButton` is meaningless; `.errorAction` represents a state. See: [Use class with semantics in mind](https://www.w3.org/QA/Tips/goodclassnames). Use unambiguous names from the project's ubiquitous language: `activeTab`, `activeSubtab` — not `.active`. Presentational, framework-generic, or agent-generic class names — ones naming appearance, a layout box, a visual rank, or the widget the element already is (`btn`, `card`, `row`, `primary`), not the domain — are meaningless the same way. Name the domain concept before adding a class; if the name would restate the element's type, its appearance, or its rank, style the element or attribute and drop the class.
- Modular CSS: each file groups conceptually-related functionality, does one thing, and minimizes dependence on other CSS files.
- All colors via CSS custom properties. Never hardcode hex or rgb in rules. Define custom properties on `:root` in the CSS file that owns the concept. If a dark mode override is needed, define it in `@media (prefers-color-scheme: dark)` in the same file.
- System font stacks by default. No CDN fonts unless the project spec requires a brand typeface — and if it does, self-host; do not load from third-party CDNs at runtime. Scalable font sizes using `clamp()` — define a font scale as custom properties on `:root` and use those for all `font-size` declarations. No fixed `px` or bare `rem` font sizes in rules.
- Mobile-first. Base styles target small screens; widen with `min-width` media queries. Images: `max-width: 100%; height: auto`. Overlay positioning uses percentages. No layout element should require horizontal scrolling at the project's minimum target viewport width (typically 320px).
- Light/dark theme via `prefers-color-scheme`. Unless otherwise stated by the user, provide both. Define the primary palette on `:root`, the alternate in the media query. No manual toggle unless the project spec requires one.
- **Unit conventions.** `px` for borders — sub-pixel borders render poorly in fractional units. `rem` for padding, margin, gap, border-radius, and box-shadow — these scale with the root font-size and stay proportional to the containers they belong to. `clamp()` custom properties for font sizes (already stated above). Do not mix: a `rem`-padded, `rem`-radiused card with a `px` shadow is a unit mismatch that scales unevenly.
- **Transition consolidation.** When multiple properties in a `transition` declaration share the same duration and timing function, use `all` instead of enumerating each property. Listing three properties with identical timings restates the same value three times.

  ❌ Same duration repeated per property:
  ```css
  transition: border-color var(--dur-fast),
    background var(--dur-fast),
    color var(--dur-fast);
  ```

  ✅ Consolidated:
  ```css
  transition: all var(--dur-fast);
  ```

  Use individual properties only when they need *different* durations or timing functions.
- **Defensive selectors.** Do not use positional pseudo-classes (`:last-child`, `:first-of-type`, `:nth-last-child`) on containers where JavaScript adds or removes children. The selector breaks silently when the child count changes. Pin to a known structural position with `:nth-child(n)`, or use a class.

  ❌ Breaks when JS appends a sibling:
  ```css
  .card > span:last-child { color: var(--text-dim); }
  ```

  ✅ Stable regardless of dynamic children:
  ```css
  .card > span:nth-child(2) { color: var(--text-dim); }
  ```

#### Selector Redundancy

A class or id that repeats what the element, its attributes, or its ARIA role already says (see [Semantic Markup](#semantic-markup)) adds nothing. Drop the redundant name, or fragment of a name, and select by the markup instead.

- Replace classes that restate their element or layout (`tr.row`, `button.btn`, `.med-row`) with element and container selectors (`.diet tr`, `.meds > button`).
- Drop a name fragment that restates the element: `<section class="workout-section">` → `<section class="workout">`.
- Replace role-restating classes with the role: `.workout-tab` → `[role="tab"]`, `.workout-panel` → `[role="tabpanel"]`.
- Let a semantic element remove the class: `<dl>`/`<dt>`/`<dd>` make `.row` and `.label` unnecessary; `<h5>` makes `.workout-section-name` unnecessary — select `.workout > h5`.

Use element, container, attribute, and role selectors first; add a domain-named class only when none can identify the element. In JavaScript, address elements by role, key, or position — not by a class that exists only to select them. See [Shared Key](#shared-key) and [Active Object](#active-object).

### JavaScript

- **Modules.** `<script type="module">` — strict mode by default. ES modules with explicit exports. Do not wrap an entire module body in an IIFE — the module already provides scope. IIFEs remain useful for creating closures within a module (e.g. binding private state to a function).
- **Functions.** Use function declarations for named module-level functions (hoisted, readable top-down). Use arrow functions instead of anonymous function expressions when `this` doesn't matter or is wanted from the enclosing context. Use function expressions when the handler needs `this` bound to the element by `addEventListener`.
- **Variables.** Declare with `const` or `let`, close to first use. Minimize the visibility of the identifier, but maximize the stability of the implementation — keep the variable narrow, but keep the function it references in a stable scope so you aren't punishing the engine. No assignment to undeclared identifiers.
- **Function allocation.** Any anonymous function inside a repeated code path (loop, handler, render, timer) that doesn't close over per-execution state is a redundant allocation. Define functions once at a stable scope; reference them from the hot path.

  | Approach | Readability | Performance | Use when |
  |---|---|---|---|
  | Inline anonymous | High (logic in place) | Low (constant re-creation) | One-shot code paths only |
  | Hoisted named | Medium (jump to def) | High (single allocation) | Loops, renders, handlers |
  | Event delegation | Medium (abstracted) | Highest (minimal footprint) | Large/dynamic DOM trees |

  How to spot the anti-pattern: any anonymous function defined inside a function that runs more than once. If you can move it outside and nothing breaks, it should be outside.

  ❌ Function recreated on every click:
  ```javascript
  revealBtn.addEventListener("click", () => {
    const html = parts.map(
      ([k, v]) => "<strong>" + k + ":</strong> " + v
    ).join("<br>");
  });
  ```

  ✅ Formatter defined once, referenced by name:
  ```javascript
  function formatKeyValue([k, v]) {
    return "<strong>" + k + ":</strong> " + v;
  }

  revealBtn.addEventListener("click", () => {
    const html = parts.map(formatKeyValue)
      .join("<br>");
  });
  ```
- **Naming conventions.** Constants: `UPPER_SNAKE_CASE`. Functions/variables: `camelCase`. Classes: `PascalCase`. Booleans prefixed: `is`/`has`/`does`/`can`. Event handler functions: `[object][EventName]Handler` (e.g. `itemClickHandler`, `formSubmitHandler`). Functions that process results but do not receive an event object are not handlers — name them by what they do (e.g. `validateInput`, `saveRecord`). Give each identifier a meaningful name from the project's ubiquitous language.
- **Identifier naming.** Materially accurate. Names describe the domain reality, not the programming artifact. No generic state words (`active`, `hidden`, `val`, `data`, `item`). No abbreviations (`cmap`, `mq`, `expl`) — use full terms (`conceptMap`, `masterQuiz`, `explanation`). State variables within a module should mirror the module's DOM prefix to maintain a single address space.

  ❌ Generic or abbreviated:
  ```javascript
  const MAP = {};
  const active = null;
  const val = getRotation();
  ```

  ✅ Materially accurate:
  ```javascript
  const ABBR_TITLES = {};
  const activeDragItem = null;
  const pelvisRotationDegrees = getRotation();
  ```
- **Guard clauses.** Use early `return` to reject invalid state at the top of a function rather than wrapping the body in a conditional. Always follow a guard clause with a blank line so the pattern stands out visually.
  ```javascript
  function update(id) {
    if (!id) return;

    // function body
  }
  ```
- **Form submission.** No form submission on Enter unless that is the intended UX. Prevent default on `keydown` where needed.
- **Strict equality.** `===` always. Do not use Boolean coercion on values that may be acceptably falsy (e.g., `if (e.pageX)`). Use `typeof`: `if (typeof e.pageX === 'number')`.
- **Concise native syntax.** Use the concise native form — optional chaining, nullish coalescing, nullish assignment, concise arrow bodies, object property shorthand, and direct boolean returns — instead of its verbose equivalent where it does not reduce clarity.

  ❌ Verbose:
  ```javascript
  const name = user && user.profile && user.profile.name;
  const limit = settings.limit !== undefined && settings.limit !== null
    ? settings.limit
    : 50;
  if (state.title === undefined || state.title === null) {
    state.title = "Untitled";
  }
  const ids = items.map(item => { return item.id; });
  const point = { x: x, y: y };
  if (count > 0) {
    return true;
  }
  return false;
  ```

  ✅ Concise:
  ```javascript
  const name = user?.profile?.name;
  const limit = settings.limit ?? 50;
  state.title ??= "Untitled";
  const ids = items.map(item => item.id);
  const point = { x, y };
  return count > 0;
  ```

  - `a ??= b` assigns only when `a` is `null` or `undefined`. Use `a ||= b` only when every falsy value of `a` (`0`, `""`, `false`, `NaN`) should take the fallback; otherwise `??=`, consistent with the Strict equality rule against coercing acceptably-falsy values.
  - A concise arrow body stays subject to the Function allocation rule on repeated paths.
  - Pass an options object with destructured defaults instead of a long positional parameter list or boolean flags: `function configure({ timeout = 500, retries = 2 } = {})` (see [Functions](#functions)).
  - For lookup, state toggling, branching, and control flow, use [Shared Key](#shared-key), [Active Object](#active-object), [Event Delegation](#event-delegation), and [Dispatch Table](#dispatch-table), with a guard clause, instead of an ad-hoc scan or nested conditional.
- **String concatenation.** Do not `+=` in a loop — each iteration creates and discards an intermediate string. Use `.join()` for uniform items; use `.map()` + `.join('')` when each item needs distinct attributes.

  ❌ `+=` in a loop creates n intermediate strings:
  ```javascript
  let html = "<ul>";
  items.forEach(item => { html += "<li>" + item + "</li>"; });
  html += "</ul>";
  ```

  ✅ Uniform items — join with delimiter (guard empty case):
  ```javascript
  if (items.length) {
    el.innerHTML = "<ul><li>" + items.join("</li><li>") + "</li></ul>";
  }
  ```

  ✅ Per-item attributes — map + join:
  ```javascript
  el.innerHTML = items.map(item =>
    "<div data-id=\"" + item.id + "\">" + item.name + "</div>"
  ).join("");
  ```
- **Regular expressions.** Prefer simple patterns. Anchor where needed to avoid false matches. Test success and failure cases.
#### DOM

Rules for working with DOM host objects through JavaScript bindings.

##### Template and cloneNode

Check [Semantic Markup](#semantic-markup) first: if HTML elements own the structure (for example `<details>` + `<summary>`, `<dialog>`, `<ol>` + `<li>`, or `<select>` + `<option>`), use them and stop.

Otherwise, when a loop builds a fixed custom element structure, build the repeated shape once outside the loop and clone it per instance, setting only the per-instance values.

"Loop" includes `for`, `while`, `for…of`, `for…in`, `.forEach`, `.map`, `.flatMap`, and `.reduce` when they build elements, plus recursive renderers called per node. Delegating the body to a named helper does not exempt the helper.

If the repeated shape is just one element with one class, the template does not earn its indirection. Avoid redundant `createElement` / `setAttribute` / `classList.add` calls per instance — but do not force the pattern where it adds more ceremony than it removes. For per-instance assignment, follow [Prefer Properties over setAttribute](#prefer-properties-over-setattribute).

##### Inline Styles in Scripts

Avoid inline styles — use CSS classes. When dynamic inline styles cannot be avoided (e.g. computed positions), assign multiple values via `element.style.cssText` rather than setting individual `style` properties one at a time.

##### Toggling State on a Subtree

Set a native attribute on a subtree root and the platform cascades that state to the whole subtree. Toggle it on the root and read it back as the state — don't loop descendants.

- `hidden` — rendering; instead of toggling `style.display`.
- `<fieldset disabled>` — disabled state of descendant form controls (except those inside its first `<legend>` child); instead of looping to set `el.disabled` on each.
- `inert` — makes a subtree unavailable: focus, hit-testing, editing, text selection, and exposure to accessibility APIs; instead of approximating it with `tabindex`, `pointer-events`, and `aria-hidden`, which don't cover the same ground.

Removing `inert` locally does not override an inert ancestor, but a modal dialog opened with `showModal()` escapes ancestor inertness.

`readonly` (JS: `readOnly`) is per control — `<textarea>` and the input types that support it — not subtree-cascadable; `<fieldset readonly>` is proposed, unshipped (as of 2026-11).

See [Semantic Markup](#semantic-markup).

##### textContent over innerHTML

Use `textContent` over `innerHTML`. Use `innerHTML` only when inserting HTML structure.

##### Prefer Properties over setAttribute

Set DOM state through properties, not `setAttribute`. Properties take typed values directly — `disabled = true` instead of `setAttribute("disabled", "")`, `tabIndex = -1` instead of `setAttribute("tabindex", "-1")`. `setAttribute` is the fallback only when no property exists: custom attributes, most SVG attributes, and ARIA attributes whose property form is not in the supported browser baseline. For `data-*` set with a static name, use `dataset`; use `setAttribute` only when the data name is computed.

For multiple values on the same element, use `Object.assign`.

❌ `setAttribute` per-property:
```javascript
el.setAttribute("id", "save");
el.setAttribute("class", "btn primary");
el.setAttribute("disabled", "");
el.textContent = "Save";
el.setAttribute("data-action", "save");
```

✅ Properties + `Object.assign` + `dataset`:
```javascript
Object.assign(el, {
  id: "save",
  className: "btn primary",
  textContent: "Save",
  disabled: true,
});
el.dataset.action = "save";
```

When `setAttribute` is the right tool (SVG attributes, custom attributes) and multiple values are going on the same element, batch them via `Object.entries` instead of repeating the call:

❌ Repeated `setAttribute`:
```javascript
markerEl.setAttribute("id", markerId);
markerEl.setAttribute("markerWidth", "8");
markerEl.setAttribute("markerHeight", "6");
markerEl.setAttribute("refX", "8");
markerEl.setAttribute("refY", "3");
markerEl.setAttribute("orient", "auto");
```

✅ Property where it exists, `Object.entries` for the rest:
```javascript
markerEl.id = markerId;
Object.entries({
  markerWidth: "8",
  markerHeight: "6",
  refX: "8",
  refY: "3",
  orient: "auto",
}).forEach(([k, v]) => markerEl.setAttribute(k, v));
```

This rule pairs with [Template and cloneNode](#template-and-clonenode): the per-instance assignment site is where the property-vs-`setAttribute` choice matters most.

---

## Comments

Comments are a failure of the code to express itself. When one is necessary, it should justify its existence.

- Comments explain *why*, not *what*. If the comment restates the code, delete it.
- Comment prose follows the Editorial Rules (ER) in `editorial-rules.md`. Read them on demand when a comment needs more than a line.
- Avoid comments likely to become obsolete. A comment that drifts from the code it describes is worse than no comment.
- No decorative banner or landmark comments (`═══`, `───`, `****`, `/* ── Section ── */`). Use code structure — function names, module boundaries, blank lines — to communicate organization.
- Avoid file header comments, except for necessary information that cannot be placed more locally.
- A comment *is* warranted when code intentionally violates a project convention. State the violation, why it exists, and how it is handled instead. Without this, a future reader will "fix" the code back to the convention and break the design.
- A comment *is* warranted in a `catch` block that intentionally suppresses an error. State what operation failed, why the failure is acceptable, and what the user loses. An empty `catch` body without a comment is indistinguishable from a bug.
- Remove dead comments. Commented-out code, obsolete TODOs, and notes that no longer apply are clutter. They mislead readers and accumulate. If the code is gone, the comment goes with it. Version control preserves history — the comment does not need to.

---

## Version Control

- Atomic commits: one logical, cohesive change per commit. A commit should do one thing and do it completely — all files affected by that change, nothing unrelated.
