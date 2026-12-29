"use strict";
const $=id=>document.getElementById(id);let current=null;
function calculate(){
 try{if(typeof globalThis.corbelQuery!=="function")throw Error("Dart runtime unavailable");
 const request={query:$("query").value,mode:$("mode").value,edits:Number($("edits").value),limit:Number($("limit").value)};
 current=JSON.parse(globalThis.corbelQuery(JSON.stringify(request)));$("results").replaceChildren();
 if(!current.ok){$("state").textContent=current.error;$("download").disabled=true;return;}
 $("state").textContent=current.rows.length+" matches · compiled Dart engine";
 for(const row of current.rows){const div=document.createElement("div");div.className="result";const name=document.createElement("strong");name.textContent=row.text;const score=document.createElement("span");score.textContent="Score "+row.score.toFixed(4);const dist=document.createElement("span");dist.textContent="Edits "+row.distance;div.append(name,score,dist);$("results").append(div);}
 $("json").textContent=JSON.stringify(current,null,2);$("download").disabled=false;
 }catch(e){current=null;$("state").textContent="Dart runtime error: no substitute results.";$("download").disabled=true;$("results").replaceChildren();}
}
function preset(query,mode,edits,limit){$("query").value=query;$("mode").value=mode;$("edits").value=String(edits);$("limit").value=String(limit);calculate();}
for(const id of ["query","mode","edits","limit"])$(id).addEventListener("input",calculate);
$("preset-exact").onclick=()=>preset("sea","exact",1,3);$("preset-fuzzy").onclick=()=>preset("databae","fuzzy",1,2);$("preset-spell").onclick=()=>preset("quikc","spelling",2,5);$("preset-compound").onclick=()=>preset("quikc brwon fxo","compound",2,5);$("reset").onclick=()=>preset("sea","exact",1,3);
$("download").onclick=()=>{if(!current?.ok)return;const url=URL.createObjectURL(new Blob([JSON.stringify(current,null,2)],{type:"application/json"}));const a=document.createElement("a");a.href=url;a.download="corbel-result.json";a.click();setTimeout(()=>URL.revokeObjectURL(url),0);};
fetch("./source.txt").then(r=>{if(!r.ok)throw Error("Source receipt missing");return r.text()}).then(v=>$("source").textContent="Source commit: "+v.trim()).catch(()=>{$("source").textContent="Source commit unavailable.";});
calculate();