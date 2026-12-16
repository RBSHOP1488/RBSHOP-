import { chromium } from "playwright";
import fs from "node:fs/promises";

const url = "https://ttd.vaultedvaluesx.com/value-list";
const browser = await chromium.launch({ headless: true });
const page = await browser.newPage({ viewport: { width: 1440, height: 1000 } });

try {
  await page.goto(url, { waitUntil: "domcontentloaded", timeout: 60000 });
  await page.waitForTimeout(5000);

  // Expand the public list in small steps; stop if the site stops adding cards.
  let previous = 0;
  for (let step = 0; step < 40; step++) {
    const count = await page.locator('a[href*="/ttd/items/"]').count();
    if (count >= 529 || count === previous) {
      const button = page.getByRole("button", { name: /load more items/i });
      if (!(await button.count()) || !(await button.first().isVisible().catch(() => false))) break;
      await button.first().click();
      await page.waitForTimeout(1200);
    } else {
      previous = count;
      const button = page.getByRole("button", { name: /load more items/i });
      if (!(await button.count()) || !(await button.first().isVisible().catch(() => false))) break;
      await button.first().click();
      await page.waitForTimeout(1200);
    }
  }

  const units = await page.locator('a[href*="/ttd/items/"]').evaluateAll(anchors => {
    const seen = new Set();
    const result = [];
    for (const a of anchors) {
      const name = (a.innerText || a.textContent || "").trim().replace(/\\s+/g, " ");
      const href = a.href;
      if (!name || seen.has(href)) continue;
      seen.add(href);

      let card = a;
      for (let i = 0; i < 7 && card.parentElement; i++) {
        if (card.querySelector("img") && (card.innerText || "").length < 1800) break;
        card = card.parentElement;
      }
      const text = (card.innerText || "").trim();
      const categoryLink = [...card.querySelectorAll("a")].find(x => x !== a && !x.href.includes("/ttd/items/"));
      const category = categoryLink ? (categoryLink.innerText || "").trim() : "";
      const image = card.querySelector("img");
      const imageUrl = image ? (image.currentSrc || image.src || image.getAttribute("src") || "") : "";
      result.push({
        name,
        rarity: category || "Unknown",
        description: "",
        image_url: imageUrl || null,
        source_url: href,
        _debug: {
          cardText: text.slice(0, 500),
          cardClass: card.className || "",
          anchorClass: a.className || "",
          labels: [...card.querySelectorAll("*")].filter(el => {
            const t = (el.innerText || "").trim();
            return t && t.length < 40 && /exclusive|celestial|ultimate/i.test(t);
          }).slice(0, 8).map(el => ({ tag: el.tagName, text: (el.innerText || "").trim(), cls: el.className || "" }))
        }
      });
    }
    return result;
  });

  if (units.length < 100) {
    throw new Error(`Only found ${units.length} items; refusing to publish an incomplete export.`);
  }
  await fs.mkdir("data", { recursive: true });
  await fs.writeFile("data/ttd-units.json", JSON.stringify(units, null, 2) + "\n");
  console.log(`Exported ${units.length} TTD items.`);
} finally {
  await browser.close();
}
