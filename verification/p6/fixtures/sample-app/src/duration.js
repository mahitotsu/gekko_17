import ms from "ms";

// "1h" などの文字列を秒に直す
export function toSeconds(text) {
  const v = ms(text);
  if (typeof v !== "number") throw new Error(`invalid duration: ${text}`);
  return v / 1000;
}
