"use strict";

/**
 * Čista logika za vračanje podatkov iz zbirke `history` (brez Firebase, da jo
 * je mogoče preizkusiti). Skripta `restore-history.js` jo uporabi nad pravo
 * bazo.
 *
 * Zbirka `history` hrani za vsako spremembo dokumenta: `op` (create / update /
 * delete), `fields` (katera polja so se spremenila), `before` (stare vrednosti
 * teh polj; pri brisanju ves dokument) in `snapshot` (ves dokument po
 * spremembi). Stanje ob času T dobimo tako, da od DANAŠNJEGA stanja razveljavimo
 * vse spremembe po času T, od najnovejše proti najstarejši.
 */

/**
 * @param {Array<object>} entries zapisi iz `history` po času T, UREJENI OD
 *   NAJNOVEJŠEGA PROTI NAJSTAREJŠEMU.
 * @param {Map<string, object|null>} current trenutni dokumenti po ključu
 *   `zbirka/id`; manjkajoč dokument = null.
 * @returns {Map<string, object|null>} stanje ob času T po ključu `zbirka/id`
 *   (null = takrat dokumenta še ni bilo). Samo dokumenti, ki so se po T
 *   spremenili.
 */
function stateBefore(entries, current) {
  const result = new Map();
  for (const e of entries) {
    const key = `${e.collection}/${e.id}`;
    let doc = result.has(key) ? result.get(key) : clone(current.get(key) ?? null);

    if (e.op === "create") {
      doc = null;
    } else if (e.op === "delete") {
      doc = clone(e.before);
    } else if (e.op === "update") {
      if (doc === null) {
        // Dokument je bil po tej spremembi izbrisan, brisanje pa ni v
        // zgodovini (npr. starejša različica aplikacije). Iz posnetka sestavimo
        // dokument in razveljavimo spremembo.
        doc = clone(e.snapshot);
      }
      if (doc !== null) {
        for (const field of e.fields ?? []) {
          doc[field] = clone((e.before ?? {})[field] ?? null);
        }
      }
    }
    result.set(key, doc);
  }
  return result;
}

/** Zapisi, ki jih je treba izvesti, da se baza vrne na [restored]. */
function planRestore(restored, current) {
  const ops = [];
  for (const [key, doc] of restored) {
    const now = current.get(key) ?? null;
    if (JSON.stringify(sortKeys(doc)) === JSON.stringify(sortKeys(now))) continue;
    ops.push(doc === null ? {op: "delete", key} : {op: "set", key, doc});
  }
  return ops.sort((a, b) => a.key.localeCompare(b.key));
}

function clone(v) {
  return v === null || v === undefined ? null : JSON.parse(JSON.stringify(v));
}

function sortKeys(v) {
  if (Array.isArray(v)) return v.map(sortKeys);
  if (v && typeof v === "object") {
    return Object.fromEntries(
        Object.keys(v).sort().map((k) => [k, sortKeys(v[k])]),
    );
  }
  return v;
}

module.exports = {stateBefore, planRestore};
