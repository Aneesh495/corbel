import { chromium } from "playwright";
import { readFile } from "node:fs/promises";
import assert from "node:assert/strict";
const [dir,url]=process.argv.slice(2);
const refs=JSON.parse(await readFile(dir+"/reference.json","utf8"));
const browser=await chromium.launch({headless:true});
try{for(const width of [1280,375]){
 const page=await browser.newPage({viewport:{width,height:800}});const errors=[];page.on("pageerror",e=>errors.push(String(e)));await page.goto(url);await page.waitForFunction(()=>typeof window.corbelQuery==="function");
 assert.deepEqual(await page.locator("#limit option").allTextContents(),["1","2","3","4","5","6","7","8"]);
 for(const {request,result} of refs){
  await page.locator("#query").fill(request.query);
  await page.locator("#mode").selectOption(request.mode);
  await page.locator("#limit").selectOption(String(request.limit));
  if(request.mode!=="exact")await page.locator("#edits").selectOption(String(request.edits));
  if(request.mode==="fuzzy"){
   await page.locator("#prefix").selectOption(String(request.prefixLength??3));
   await page.locator("#swaps").setChecked(request.transpositions??true);
  }
  assert.equal(await page.locator("#prefix").isDisabled(),request.mode!=="fuzzy");
  assert.equal(await page.locator("#swaps").isDisabled(),request.mode!=="fuzzy");
  const actual=JSON.parse(await page.locator("#json").textContent());assert.deepEqual(actual,result);
  assert.deepEqual(await page.locator("#results strong").allTextContents(),result.rows.map(row=>row.text));
  const w=result.work;assert.equal(await page.locator("#work").textContent(),w?`Ranked nodes: ${w.visitedNodes} · terminal entries: ${w.terminalEntries} · distance rows: ${w.distanceRows} · peak retained: ${w.peakRetained}`:"");
 }
 await page.locator("#preset-swap").click();assert.ok((JSON.parse(await page.locator("#json").textContent())).rows.some(row=>row.text==="database index"));
 await page.locator("#swaps").uncheck();assert.ok(!(JSON.parse(await page.locator("#json").textContent())).rows.some(row=>row.text==="database index"));
 await page.locator("#preset-compound").click();assert.equal((JSON.parse(await page.locator("#json").textContent())).rows[0].text,"quick brown fox");
 await page.locator("#reset").click();assert.equal((JSON.parse(await page.locator("#json").textContent())).rows[0].text,"search engine");
 const download=page.waitForEvent("download");await page.locator("#download").click();const d=await download;assert.equal(d.suggestedFilename(),"corbel-result.json");assert.deepEqual(JSON.parse(await readFile(await d.path(),"utf8")),JSON.parse(await page.locator("#json").textContent()));
 assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),true);
 assert.deepEqual(errors,[]);await page.close();
}console.log("Actual Dart-to-JavaScript engine matches native Dart exact/fuzzy/spelling/compound results and traversal counts, transposition toggle, reset, exact export and mobile.");}finally{await browser.close();}