#!/usr/bin/env bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL to capture.}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to the evidence output directory.}"
CAPTURE_DIR="$(mkdir -p "$CAPTURE_DIR" && cd "$CAPTURE_DIR" && pwd)"
case "$CAPTURE_DIR/" in "$PROJECT_DIR/"*) echo 'Capture evidence must be outside the project source.' >&2; exit 1;; esac
export CAPTURE_URL CAPTURE_DIR
/usr/bin/time -p node --input-type=module - "$PROJECT_DIR" <<'NODE'
import { createRequire } from 'node:module';
import { readFileSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';

const project=process.argv[2];
const output=process.env.CAPTURE_DIR;
const url=process.env.CAPTURE_URL;
const runtime=join(process.env.HOME,'.local/share/omgithub-playwright');
let browser;
let exitCode=1;
const temporary=error=>Object.assign(error,{exitCode:75});
try {
  if(!/^https?:\/\//i.test(url)) throw new Error('CAPTURE_URL must be an absolute HTTP(S) URL.');
  mkdirSync(output,{recursive:true});
  const require=createRequire(join(runtime,'package.json'));
  let chromium;
  try { ({chromium}=require('playwright')); }
  catch(error) { throw temporary(new Error(`Browser automation is unavailable: ${error.message}`)); }
  const config=JSON.parse(readFileSync(join(runtime,process.platform==='darwin'?'metal.json':'linux.json'),'utf8'));
  if(process.platform==='linux') process.env.DISPLAY ||= ':'+readFileSync(join(runtime,'display'),'utf8').trim();
  try { browser=await chromium.launch({...config.browser.launchOptions,timeout:30000}); }
  catch(error) { throw temporary(new Error(`Could not launch capture browser: ${error.message}`)); }
  for(const [name,width,height] of [['desktop',1440,900],['mobile',390,844]]) {
    let page;
    try { page=await browser.newPage({viewport:{width,height},deviceScaleFactor:1}); }
    catch(error) { throw temporary(new Error(`Could not create ${name} browser page: ${error.message}`)); }
    page.setDefaultTimeout(20000);
    const pageErrors=[];
    const failedResources=[];
    page.on('pageerror',error=>pageErrors.push(error.message));
    page.on('console',message=>{if(message.type()==='error')pageErrors.push(message.text())});
    page.on('response',response=>{
      const status=response.status();
      if(status>=400){
        const resourceUrl=response.url();
        if(!resourceUrl.endsWith('/favicon.ico')) failedResources.push(`${status} ${resourceUrl}`);
      }
    });
    let response;
    try { response=await page.goto(url,{waitUntil:'load',timeout:45000}); }
    catch(error) { await page.close().catch(()=>{}); throw temporary(new Error(`Temporary navigation failure for ${url}: ${error.message}`)); }
    if(!response?.ok()) {
      const status=response?.status();
      await page.close().catch(()=>{});
      if(!response||[408,425,429,500,502,503,504].includes(status)) throw temporary(new Error(`Temporary preview response while loading ${url}: HTTP ${status??'unavailable'}`));
      throw new Error(`Preview returned HTTP ${status} for ${url}`);
    }
    try {
      await page.locator('body').waitFor({state:'visible',timeout:15000});
      await page.locator('.arena').waitFor({state:'visible',timeout:15000});
      await page.waitForFunction(()=>document.readyState==='complete'&&document.body.innerText.trim().length>80,{timeout:15000});
      await page.waitForTimeout(1200);
      const rendered=await page.evaluate(()=>({title:document.title,text:document.body.innerText.trim(),width:document.documentElement.scrollWidth,height:document.documentElement.scrollHeight}));
      if(!rendered.title||!rendered.text.includes('ROYAL RIVALS')||rendered.width<300||rendered.height<300) throw new Error(`${name} view did not render the expected game content: ${JSON.stringify(rendered)}`);
      if(pageErrors.length) throw new Error(`${name} view reported browser errors: ${pageErrors.join('; ')}`);
      if(failedResources.length) throw new Error(`${name} view reported failed resources: ${failedResources.join('; ')}`);
      await page.screenshot({path:join(output,`final-${name}.png`),fullPage:false,timeout:30000});
      console.log(`Captured ${name} ${width}x${height}: ${join(output,`final-${name}.png`)}`);
    } catch(error) { await page.close().catch(()=>{}); throw error; }
    await page.close();
  }
  exitCode=0;
} catch(error) {
  console.error(error);
  exitCode=error.exitCode??1;
} finally {
  if(browser) try { await browser.close(); } catch(error) { console.error(`Could not close capture browser: ${error.message}`); if(exitCode===0) exitCode=75; }
}
process.exitCode=exitCode;
NODE
