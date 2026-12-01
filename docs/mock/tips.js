// data-tip="番号|説明|x,y" を付けた部品を赤い枠で囲み、窓の左上から (x, y) の位置(窓の外の余白も可) に番号付きの吹き出しを置いて、線でつなぐ。
// 吹き出しは画面の文字に重ならない空いた場所に置く
window.addEventListener("load", () => {
  const box = document.querySelector(".window").getBoundingClientRect();
  // 窓の外の余白にも置けるよう、窓と同じ位置の層を body に作る
  const win = document.createElement("div");
  Object.assign(win.style, { position: "absolute", left: `${box.left + scrollX}px`, top: `${box.top + scrollY}px`,
                             width: `${box.width}px`, height: `${box.height}px`, overflow: "visible", zIndex: 20 });
  document.body.appendChild(win);
  const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
  svg.setAttribute("class", "tip-lines");
  svg.setAttribute("width", box.width + 400);
  svg.setAttribute("height", box.height);
  svg.style.overflow = "visible";
  win.appendChild(svg);

  const nearest = (rect, px, py) => [
    Math.max(rect.x, Math.min(px, rect.x + rect.w)),
    Math.max(rect.y, Math.min(py, rect.y + rect.h)),
  ];

  for (const el of document.querySelectorAll("[data-tip]")) {
    const [num, text, at] = el.dataset.tip.split("|");
    const [bx, by] = at.split(",").map(Number);
    const r = el.getBoundingClientRect();
    const ring = { x: r.left - box.left - 4, y: r.top - box.top - 4, w: r.width + 8, h: r.height + 8 };

    const frame = document.createElement("div");
    frame.className = "ring";
    Object.assign(frame.style, { left: `${ring.x}px`, top: `${ring.y}px`, width: `${ring.w}px`, height: `${ring.h}px` });
    win.appendChild(frame);

    const tip = document.createElement("div");
    tip.className = "tip";
    tip.innerHTML = `<b>${num}</b><span>${text}</span>`;
    Object.assign(tip.style, { left: `${bx}px`, top: `${by}px` });
    win.appendChild(tip);
    const t = tip.getBoundingClientRect();
    const bubble = { x: bx, y: by, w: t.width, h: t.height };

    // 吹き出しと枠が離れていれば、近い点どうしを線でつなぐ
    const [ex, ey] = nearest(ring, bubble.x + bubble.w / 2, bubble.y + bubble.h / 2);
    const [sx, sy] = nearest(bubble, ex, ey);
    if (Math.hypot(ex - sx, ey - sy) > 6) {
      svg.insertAdjacentHTML("beforeend",
        `<line x1="${sx}" y1="${sy}" x2="${ex}" y2="${ey}" stroke="#ff3b30" stroke-width="3" stroke-linecap="round"/>` +
        `<circle cx="${ex}" cy="${ey}" r="5" fill="#ff3b30" stroke="#fff" stroke-width="2"/>`);
    }
  }
});
