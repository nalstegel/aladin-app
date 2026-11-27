#!/usr/bin/env node
"use strict";

/**
 * Vrne dokumente na stanje ob izbranem času iz zbirke `history`.
 *
 *   node restore-history.js --at 2026-11-27T08:00:00+01:00
 *   node restore-history.js --at 2026-11-27T08:00:00+01:00 --collections items,orders
 *   node restore-history.js --at 2026-11-27T08:00:00+01:00 --apply
 *
 * Brez `--apply` samo izpiše, kaj bi spremenilo (suho zaganjanje). Potrebuje
 * Googlove poverilnice lastnika:
 *   gcloud auth application-default login
 *   export GOOGLE_CLOUD_PROJECT=<id projekta>
 *
 * Čas je STREŽNIŠKI čas zapisa v bazo (`serverAt`), ne čas telefona. Zgodovino
 * pišejo samo različice aplikacije s popravkom (plan.md §4.20): kar je povozila
 * stara različica, v njej ni.
 */

const {initializeApp} = require("firebase-admin/app");
const {getFirestore, Timestamp, FieldValue} = require("firebase-admin/firestore");
const {stateBefore, planRestore} = require("./history_restore");

function arg(name) {
  const i = process.argv.indexOf(`--${name}`);
  return i < 0 ? null : process.argv[i + 1] ?? true;
}

async function main() {
  const at = arg("at");
  if (!at || at === true || Number.isNaN(Date.parse(at))) {
    console.error("Podaj čas: --at 2026-11-27T08:00:00+01:00");
    process.exit(2);
  }
  const apply = process.argv.includes("--apply");
  const only = (arg("collections") || "").split(",").filter(Boolean);

  initializeApp();
  const db = getFirestore();

  const snap = await db.collection("history")
      .where("serverAt", ">", Timestamp.fromDate(new Date(at)))
      .orderBy("serverAt", "desc")
      .get();
  const entries = snap.docs.map((d) => d.data())
      .filter((e) => only.length === 0 || only.includes(e.collection));
  console.log(`Sprememb po ${at}: ${entries.length}`);

  const keys = [...new Set(entries.map((e) => `${e.collection}/${e.id}`))];
  const current = new Map();
  for (const key of keys) {
    const doc = await db.doc(key).get();
    current.set(key, doc.exists ? doc.data() : null);
  }

  const plan = planRestore(stateBefore(entries, current), current);
  for (const p of plan) console.log(`${p.op.padEnd(6)} ${p.key}`);
  console.log(`Dokumentov za vrnitev: ${plan.length}`);
  if (!apply) {
    console.log("Suho zaganjanje: nič ni zapisano. Za zapis dodaj --apply.");
    return;
  }

  for (const p of plan) {
    const ref = db.doc(p.key);
    if (p.op === "delete") await ref.delete();
    else await ref.set(p.doc);
    await db.collection("history").add({
      at: new Date().toISOString(),
      serverAt: FieldValue.serverTimestamp(),
      collection: p.key.split("/")[0],
      id: p.key.split("/")[1],
      op: "restore",
      userId: "",
      userName: "restore-history.js",
      restoredTo: at,
    });
  }
  console.log("Končano.");
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
