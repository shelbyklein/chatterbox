'use strict';

const { ENGINE } = require('./engine.js');

/**
 * A page, or one frame inside it. `cdp` is where its commands go: the tab's own connection, or a
 * second one for a frame from another site (Chrome runs those as separate targets).
 */
class Scope {
  constructor(root, cdp, { frameId = null, frame = null, reopen, owned = [] }) {
    Object.assign(this, { root, cdp, frameId, frame, reopen, owned, doc: null });
  }

  get isMain() { return !this.frame; }

  async document() {
    if (!this.doc) this.doc = await this.reopen();
    return this.doc;
  }

  forget() { this.doc = null; }

  async call(byValue, op, args) {
    for (let attempt = 0; ; attempt += 1) {
      const objectId = await this.document();
      try {
        const res = await this.cdp.send('Runtime.callFunctionOn', {
          objectId,
          functionDeclaration: ENGINE,
          arguments: [{ value: op }, ...args.map((a) => (a?.objectId ? { objectId: a.objectId } : { value: a ?? null }))],
          returnByValue: byValue,
          awaitPromise: true,
          userGesture: true,
        });
        if (res.exceptionDetails) {
          throw new Error(String(res.exceptionDetails.exception?.description || res.exceptionDetails.text).split('\n')[0]);
        }
        return byValue ? res.result?.value : res.result;
      } catch (err) {
        // The page moved on before the step began, so it's safe to start again on the new one.
        const stale = /Could not find object|Cannot find context|belongs to different/i.test(err.message);
        if (!stale || attempt > 0 || args.some((a) => a?.objectId)) throw err;
        this.forget();
      }
    }
  }

  /** Runs a page step and returns its value. */
  value(op, ...args) { return this.call(true, op, args); }

  /** Runs a page step and returns a handle to an element or a list of them (null for none). */
  async handle(op, ...args) {
    const res = await this.call(false, op, args);
    return res?.objectId ? { objectId: res.objectId } : null;
  }

  /** The elements in a list handle, each with its own handle. */
  async items(list) {
    if (!list) return [];
    const { result } = await this.cdp.send('Runtime.getProperties', { objectId: list.objectId, ownProperties: true });
    return result.filter((p) => /^\d+$/.test(p.name) && p.value?.objectId).map((p) => ({ objectId: p.value.objectId }));
  }

  async close() {
    for (const c of this.owned) await c.close();
  }
}

const handleOf = (cdp, expression) => async () => (await cdp.send('Runtime.evaluate', { expression })).result.objectId;

function mainScope(cdp) {
  return new Scope(cdp, cdp, { reopen: handleOf(cdp, 'document') });
}

/** Steps into the frame `target` names inside `outer`. */
async function childScope(outer, target, { locate, connectFrame }) {
  const found = await locate(outer, target);
  if (!found) throw new Error(`No frame matches "${target}".`);
  const { node } = await outer.cdp.send('DOM.describeNode', { objectId: found.objectId, depth: 1, pierce: true });
  if (!/^I?FRAME$/i.test(node.nodeName)) throw new Error(`"${target}" is a <${node.nodeName.toLowerCase()}>, not a frame.`);
  const frame = [...(outer.frame || []), target];
  if (node.contentDocument?.backendNodeId) {
    // Asked again each time, because the frame may have loaded another page since.
    const reopen = async () => {
      const now = await outer.cdp.send('DOM.describeNode', { objectId: found.objectId, depth: 1, pierce: true });
      const { backendNodeId } = now.node.contentDocument || {};
      if (!backendNodeId) throw new Error(`The frame "${target}" is gone.`);
      return (await outer.cdp.send('DOM.resolveNode', { backendNodeId })).object.objectId;
    };
    return new Scope(outer.root, outer.cdp, { frameId: node.frameId, frame, reopen, owned: outer.owned });
  }
  const cdp = await connectFrame(node.frameId);
  if (!cdp) throw new Error(`The frame "${target}" hasn't loaded yet.`);
  return new Scope(outer.root, cdp, { frame, reopen: handleOf(cdp, 'document'), owned: [...outer.owned, cdp] });
}

module.exports = { Scope, mainScope, childScope };
