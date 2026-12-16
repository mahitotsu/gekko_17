// P6-2 ③: Box の中から、Box の外の dev server（host.box.internal:3000）に届くか
for (const u of ["http://host.box.internal:3000/", "http://127.0.0.1:3000/"]) {
  try {
    const r = await fetch(u, { signal: AbortSignal.timeout(8000) });
    console.log(`${u} -> ${r.status} ${(await r.text()).slice(0, 60).replace(/\n/g, " ")}`);
  } catch (e) { console.log(`${u} -> 失敗 ${e.cause?.code ?? e.name} ${e.cause?.message ?? e.message}`); }
}
