// The queue's order helpers (playOrder.ts). Run: npm test
import assert from "node:assert/strict";
import test from "node:test";
import { appendAll, shuffledOrder, straightOrder } from "./playOrder.ts";

test("a huge folder goes into the queue whole", () => {
  // ("Add to queue" on a folder of 150,000 files: spread into one push, it overflowed the stack.)
  const queue = ["a"];
  const folder = Array.from({ length: 150_000 }, (_, i) => `/Music/Big/${i}.flac`);
  appendAll(queue, folder);
  assert.equal(queue.length, 150_001);
  assert.equal(queue[0], "a");
  assert.equal(queue[1], "/Music/Big/0.flac");
  assert.equal(queue.at(-1), "/Music/Big/149999.flac");
  appendAll(queue, []);
  assert.equal(queue.length, 150_001);
});

test("shuffling and back", () => {
  const order = shuffledOrder(5, 2, () => 0.5);
  assert.equal(order[0], 2);
  assert.deepEqual([...order].sort(), [0, 1, 2, 3, 4]);
  assert.deepEqual(straightOrder([3, 0, 2, 1]), [1, 3, 2, 0]);
});
