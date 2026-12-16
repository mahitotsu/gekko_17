import { test } from "node:test";
import assert from "node:assert/strict";
import { toSeconds } from "../src/duration.js";

test("1h は 3600 秒", () => assert.equal(toSeconds("1h"), 3600));
test("不正な値は例外", () => assert.throws(() => toSeconds("abc")));
