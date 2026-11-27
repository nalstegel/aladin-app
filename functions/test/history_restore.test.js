"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const {stateBefore, planRestore} = require("../history_restore");

const item = (over = {}) => ({id: "A-1", status: "ready", notes: "", ...over});

test("razveljavi spremembe po času T, od najnovejše proti najstarejši", () => {
  const current = new Map([["items/A-1", item({status: "drying", notes: "x"})]]);
  const entries = [
    // najnovejša: status ready → drying
    {collection: "items", id: "A-1", op: "update", fields: ["status"],
      before: {status: "ready"}},
    // starejša: opomba "" → "x"
    {collection: "items", id: "A-1", op: "update", fields: ["notes"],
      before: {notes: ""}},
  ];

  const restored = stateBefore(entries, current);

  assert.deepEqual(restored.get("items/A-1"), item({status: "ready", notes: ""}));
});

test("več sprememb istega polja: obvelja najstarejša stara vrednost", () => {
  const current = new Map([["items/A-1", item({status: "ready"})]]);
  const entries = [
    {collection: "items", id: "A-1", op: "update", fields: ["status"],
      before: {status: "finishing"}},
    {collection: "items", id: "A-1", op: "update", fields: ["status"],
      before: {status: "drying"}},
  ];
  assert.equal(stateBefore(entries, current).get("items/A-1").status, "drying");
});

test("ustvarjen dokument ob času T še ne obstaja", () => {
  const current = new Map([["items/N-1", item({id: "N-1"})]]);
  const entries = [{collection: "items", id: "N-1", op: "create", snapshot: {}}];
  assert.equal(stateBefore(entries, current).get("items/N-1"), null);
});

test("izbrisan dokument se vrne iz `before`", () => {
  const current = new Map();
  const entries = [{collection: "orders", id: "O-1", op: "delete",
    before: {id: "O-1", archivedAt: null}}];
  assert.deepEqual(stateBefore(entries, current).get("orders/O-1"),
      {id: "O-1", archivedAt: null});
});

test("update izbrisanega dokumenta: dokument se sestavi iz posnetka", () => {
  const current = new Map();
  const entries = [{collection: "items", id: "A-1", op: "update",
    fields: ["notes"], before: {notes: "stara"},
    snapshot: item({notes: "nova"})}];
  assert.equal(stateBefore(entries, current).get("items/A-1").notes, "stara");
});

test("načrt: zapiše samo dokumente, ki se razlikujejo", () => {
  const current = new Map([
    ["items/A-1", item({status: "drying"})],
    ["items/A-2", item({id: "A-2"})],
    ["items/A-3", item({id: "A-3"})],
  ]);
  const restored = new Map([
    ["items/A-1", item({status: "ready"})], // se je spremenil
    ["items/A-2", item({id: "A-2"})], // enak (vrstni red polj ni pomemben)
    ["items/A-3", null], // takrat ni obstajal
  ]);
  const plan = planRestore(restored, current);
  assert.deepEqual(plan.map((p) => [p.op, p.key]), [
    ["set", "items/A-1"],
    ["delete", "items/A-3"],
  ]);
});
