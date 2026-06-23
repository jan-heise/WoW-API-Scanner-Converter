# Convert-WoWAPI.ps1
# Converts APIScanner SavedVariables to a searchable HTML reference.
# No Python or Node.js required -- runs on any Windows machine.
#
# Usage:
#   .\Convert-WoWAPI.ps1 -InputFile "<path>\APIScanner.lua" [-OutputFile "wow_api.html"]
#
# SavedVariables location (retail):
#   C:\Program Files (x86)\World of Warcraft\_retail_\WTF\Account\<AccountName>\SavedVariables\APIScanner.lua

param(
    [Parameter(Mandatory=$true)]
    [string]$InputFile,
    [string]$OutputFile = "wow_api_reference.html"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# --- Lua Table Parser ---------------------------------------------------------

class LuaParser {
    [string]$Text
    [int]$Pos

    LuaParser([string]$text) {
        $this.Text = $text
        $this.Pos  = 0
    }

    [void] SkipWS() {
        while ($this.Pos -lt $this.Text.Length) {
            $ch = $this.Text[$this.Pos]
            if ($ch -in ' ',"`t","`n","`r") {
                $this.Pos++
            } elseif ($this.Pos + 1 -lt $this.Text.Length -and $this.Text.Substring($this.Pos, 2) -eq '--') {
                while ($this.Pos -lt $this.Text.Length -and $this.Text[$this.Pos] -ne "`n") { $this.Pos++ }
            } else {
                break
            }
        }
    }

    [string] ParseString() {
        $this.Pos++  # skip "
        $sb = [System.Text.StringBuilder]::new()
        while ($this.Pos -lt $this.Text.Length) {
            $ch = $this.Text[$this.Pos]
            if ($ch -eq '\') {
                $this.Pos++
                $esc = $this.Text[$this.Pos]
                $map = @{ 'n'="`n"; 't'="`t"; 'r'="`r"; '"'='"'; '\'='\'; '0'=[char]0 }
                if ($map.ContainsKey([string]$esc)) { [void]$sb.Append($map[[string]$esc]) }
                else { [void]$sb.Append($esc) }
                $this.Pos++
            } elseif ($ch -eq '"') {
                $this.Pos++
                break
            } else {
                [void]$sb.Append($ch)
                $this.Pos++
            }
        }
        return $sb.ToString()
    }

    [object] ParseNumber() {
        $start = $this.Pos
        if ($this.Text[$this.Pos] -eq '-') { $this.Pos++ }
        while ($this.Pos -lt $this.Text.Length -and [char]::IsDigit($this.Text[$this.Pos])) { $this.Pos++ }
        if ($this.Pos -lt $this.Text.Length -and $this.Text[$this.Pos] -eq '.') {
            $this.Pos++
            while ($this.Pos -lt $this.Text.Length -and [char]::IsDigit($this.Text[$this.Pos])) { $this.Pos++ }
        }
        $s = $this.Text.Substring($start, $this.Pos - $start)
        if ($s -match '\.') { return [double]$s } else { return [long]$s }
    }

    [string] ParseIdent() {
        $start = $this.Pos
        while ($this.Pos -lt $this.Text.Length -and ($this.Text[$this.Pos] -match '[A-Za-z0-9_]')) { $this.Pos++ }
        return $this.Text.Substring($start, $this.Pos - $start)
    }

    [object] ParseTable() {
        $this.Pos++  # skip {
        $arr = [System.Collections.Generic.List[object]]::new()
        $dct = [System.Collections.Generic.Dictionary[string,object]]::new()
        $hasKeys = $false

        while ($true) {
            $this.SkipWS()
            if ($this.Pos -ge $this.Text.Length) { break }
            $ch = $this.Text[$this.Pos]
            if ($ch -eq '}') { $this.Pos++; break }
            if ($ch -eq ',') { $this.Pos++; continue }

            if ($ch -eq '[') {
                $hasKeys = $true
                $this.Pos++  # skip [
                $key   = $this.ParseValue()
                $this.SkipWS()
                $this.Pos++  # skip ]
                $this.SkipWS()
                $this.Pos++  # skip =
                $value = $this.ParseValue()
                $dct[[string]$key] = $value
            } else {
                $value = $this.ParseValue()
                $arr.Add($value)
            }
        }

        if ($hasKeys) { return $dct }
        return $arr
    }

    [object] ParseValue() {
        $this.SkipWS()
        if ($this.Pos -ge $this.Text.Length) { return $null }
        $ch = $this.Text[$this.Pos]
        if ($ch -eq '"')  { return $this.ParseString() }
        if ($ch -eq '{')  { return $this.ParseTable() }
        if ($ch -eq '-' -or [char]::IsDigit($ch)) { return $this.ParseNumber() }
        if ([char]::IsLetter($ch) -or $ch -eq '_') {
            $w = $this.ParseIdent()
            if ($w -eq 'true')  { return $true }
            if ($w -eq 'false') { return $false }
            if ($w -eq 'nil')   { return $null }
            return $w
        }
        return $null
    }
}

function Parse-SavedVariables([string]$path) {
    $text = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
    $m = [regex]::Match($text, 'APIScanner_Data\s*=\s*')
    if (-not $m.Success) {
        throw "APIScanner_Data not found in file.`nDid you log out after scanning? WoW only writes SavedVariables on logout/reload."
    }
    $parser = [LuaParser]::new($text)
    $parser.Pos = $m.Index + $m.Length
    return $parser.ParseValue()
}

# --- JSON serialiser (no external deps) --------------------------------------
# NOTE: PowerShell's pipeline enumerates List[object] into Object[] when
# assigned via an if-block or function return, so we handle all IEnumerable
# types here, not just List[object].
function Obj-ToJson([object]$obj) {
    if ($null -eq $obj)  { return 'null' }
    if ($obj -is [bool]) { return $obj.ToString().ToLower() }
    if ($obj -is [long] -or $obj -is [int] -or $obj -is [double]) { return "$obj" }
    if ($obj -is [string]) {
        $s = $obj -replace '\\','\\' -replace '"','\"' -replace "`n",'\n' -replace "`r",'\r' -replace "`t",'\t'
        return "`"$s`""
    }
    if ($obj -is [System.Collections.Generic.Dictionary[string,object]]) {
        $pairs = $obj.Keys | ForEach-Object {
            $k = $_ -replace '\\','\\' -replace '"','\"'
            "`"$k`":" + (Obj-ToJson $obj[$_])
        }
        return "{" + ($pairs -join ",") + "}"
    }
    # Catch Object[], List[object], and any other enumerable (must come after string/dict checks)
    if ($obj -is [System.Collections.IEnumerable]) {
        $items = @($obj) | ForEach-Object { Obj-ToJson $_ }
        return "[" + ($items -join ",") + "]"
    }
    return "`"$($obj.ToString())`""
}

# --- Build HTML ---------------------------------------------------------------

function Build-Html([object]$data) {
    $meta       = if ($data.ContainsKey('meta'))       { $data['meta'] }       else { @{} }
    $globals    = if ($data.ContainsKey('globals'))    { $data['globals'] }    else { [System.Collections.Generic.List[object]]::new() }
    $namespaces = if ($data.ContainsKey('namespaces')) { $data['namespaces'] } else { [System.Collections.Generic.Dictionary[string,object]]::new() }
    $widgets    = if ($data.ContainsKey('widgets'))    { $data['widgets'] }    else { [System.Collections.Generic.Dictionary[string,object]]::new() }

    $version  = if ($meta.ContainsKey('version'))  { $meta['version'] }  else { '?' }
    $build    = if ($meta.ContainsKey('build'))    { $meta['build'] }    else { '?' }
    $scanDate = if ($meta.ContainsKey('scanDate')) { $meta['scanDate'] } else { '?' }

    $globalsJson    = Obj-ToJson $globals
    $namespacesJson = Obj-ToJson $namespaces
    $widgetsJson    = Obj-ToJson $widgets

    # Use verbatim here-string (@'...'@) so backticks and $ in JS are NOT interpreted by PowerShell.
    # Dynamic values are injected via placeholder replacement after.
    $template = @'
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>WoW API Reference -- __VERSION__</title>
<style>
:root{--bg:#0f1117;--surface:#1a1d27;--surface2:#21253a;--border:#2e3347;--accent:#6ea6ff;--fn:#7ee787;--ns:#58d1f5;--widget:#f6a733;--const:#d2a8ff;--text:#cdd9e5;--muted:#768390}
*{box-sizing:border-box;margin:0;padding:0}
body{font-family:'Segoe UI',system-ui,sans-serif;background:var(--bg);color:var(--text);font-size:14px}
header{background:var(--surface);border-bottom:1px solid var(--border);padding:12px 20px;display:flex;align-items:center;gap:16px;flex-wrap:wrap;position:sticky;top:0;z-index:100}
header h1{font-size:18px;font-weight:700;color:var(--accent);white-space:nowrap}
.vb{font-size:11px;color:var(--muted);background:var(--surface2);border:1px solid var(--border);border-radius:4px;padding:2px 8px}
#search{flex:1;min-width:200px;max-width:440px;background:var(--bg);border:1px solid var(--border);color:var(--text);border-radius:6px;padding:6px 12px;font-size:14px;outline:none}
#search:focus{border-color:var(--accent)}
.stats{font-size:12px;color:var(--muted);margin-left:auto;white-space:nowrap}
nav{display:flex;gap:4px;background:var(--surface);border-bottom:1px solid var(--border);padding:0 16px}
.tab{background:none;border:none;color:var(--muted);cursor:pointer;padding:10px 16px;font-size:13px;font-weight:500;border-bottom:2px solid transparent;transition:color .15s,border-color .15s}
.tab:hover{color:var(--text)}.tab.active{color:var(--accent);border-bottom-color:var(--accent)}
main{padding:20px;max-width:1200px;margin:0 auto}
section{display:none}section.active{display:block}
.item-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(280px,1fr));gap:4px}
.item{padding:4px 10px;border-radius:4px;font-family:'Cascadia Code','Fira Code',monospace;font-size:13px;cursor:default;display:flex;align-items:center;gap:6px;transition:background .1s}
.item:hover{background:var(--surface2)}.item.hidden{display:none}
.badge{font-size:10px;font-weight:600;padding:1px 5px;border-radius:3px;white-space:nowrap;text-transform:uppercase;letter-spacing:.3px}
.badge-fn{background:#1f4a2e;color:var(--fn)}.badge-ns{background:#0d3245;color:var(--ns)}
.badge-w{background:#4a2e08;color:var(--widget)}.badge-c{background:#2e1f4a;color:var(--const)}
.iv{font-size:11px;color:var(--muted);margin-left:auto}
.accordion{margin-bottom:8px;border:1px solid var(--border);border-radius:8px;overflow:hidden}.accordion.hidden{display:none}
.ah{display:flex;align-items:center;gap:10px;background:var(--surface);padding:10px 14px;cursor:pointer;user-select:none;transition:background .1s}
.ah:hover{background:var(--surface2)}.at{font-family:monospace;font-size:14px;font-weight:600}
.ac{font-size:11px;color:var(--muted);margin-left:auto}.ar{transition:transform .2s;color:var(--muted)}
.ah.open .ar{transform:rotate(90deg)}.ab{display:none;padding:8px;background:var(--bg)}
.ah.open+.ab{display:block}
.no-results{color:var(--muted);padding:40px;text-align:center;font-size:15px}
</style>
</head>
<body>
<header>
  <h1>&#9881; WoW API Reference</h1>
  <span class="vb">v__VERSION__ &middot; build __BUILD__</span>
  <span class="vb">Scanned __SCANDATE__</span>
  <input id="search" type="text" placeholder="Search functions, namespaces, methods..." autocomplete="off">
  <span class="stats" id="stats"></span>
</header>
<nav>
  <button class="tab active" data-tab="globals">Global Functions <span id="tc-globals"></span></button>
  <button class="tab" data-tab="namespaces">Namespaces (C_*) <span id="tc-namespaces"></span></button>
  <button class="tab" data-tab="widgets">Widget Methods <span id="tc-widgets"></span></button>
</nav>
<main>
  <section id="globals" class="active">
    <div id="globals-list" class="item-grid"></div>
    <p class="no-results" id="globals-empty" style="display:none">No matches found.</p>
  </section>
  <section id="namespaces">
    <div id="namespaces-list"></div>
    <p class="no-results" id="namespaces-empty" style="display:none">No matches found.</p>
  </section>
  <section id="widgets">
    <div id="widgets-list"></div>
    <p class="no-results" id="widgets-empty" style="display:none">No matches found.</p>
  </section>
</main>
<script>
const D={globals:__GLOBALS__,namespaces:__NAMESPACES__,widgets:__WIDGETS__};
function e(s){return String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');}
function renderGlobals(){
  document.getElementById('globals-list').innerHTML=D.globals.map(function(f){return '<div class="item" data-name="'+e(f)+'"><span class="badge badge-fn">fn</span><span>'+e(f)+'</span></div>';}).join('');
  document.getElementById('tc-globals').textContent='('+D.globals.length+')';
}
function renderNsMember(m){
  if(m.kind==='function') return '<div class="item" data-name="'+e(m.name)+'"><span class="badge badge-fn">fn</span><span>'+e(m.name)+'</span></div>';
  if(m.kind==='namespace'){
    var inner=(m.members||[]).map(function(sm){return '<div class="item" data-name="'+e(sm.name)+'"><span class="badge badge-c">'+e(sm.kind||'?')+'</span><span>'+e(sm.name)+'</span>'+(sm.value!=null?'<span class="iv">'+e(sm.value)+'</span>':'')+'</div>';}).join('');
    return '<div style="grid-column:1/-1;margin:4px 0 2px;font-size:12px;color:var(--muted);font-family:monospace">'+e(m.name)+'</div>'+inner;
  }
  return '<div class="item" data-name="'+e(m.name)+'"><span class="badge badge-c">'+e(m.kind||'?')+'</span><span>'+e(m.name)+'</span>'+(m.value!=null?'<span class="iv">'+e(m.value)+'</span>':'')+'</div>';
}
function renderNamespaces(){
  var html='';
  for(var ns in D.namespaces){
    var members=D.namespaces[ns];
    var fnC=members.filter(function(m){return m.kind==='function';}).length;
    html+='<div class="accordion" data-ns="'+e(ns)+'"><div class="ah" onclick="tAcc(this)"><span class="badge badge-ns">ns</span><span class="at">'+e(ns)+'</span><span class="ac">'+fnC+' fn &middot; '+members.length+' total</span><span class="ar">&#9654;</span></div><div class="ab"><div class="item-grid">'+members.map(renderNsMember).join('')+'</div></div></div>';
  }
  document.getElementById('namespaces-list').innerHTML=html;
  var nsKeys=Object.keys(D.namespaces);
  var t=nsKeys.reduce(function(s,k){return s+D.namespaces[k].length;},0);
  document.getElementById('tc-namespaces').textContent='('+nsKeys.length+' &middot; '+t+')';
}
function renderWidgets(){
  var html='';
  for(var wt in D.widgets){
    var methods=D.widgets[wt];
    html+='<div class="accordion" data-widget="'+e(wt)+'"><div class="ah" onclick="tAcc(this)"><span class="badge badge-w">frame</span><span class="at">'+e(wt)+'</span><span class="ac">'+methods.length+' methods</span><span class="ar">&#9654;</span></div><div class="ab"><div class="item-grid">'+methods.map(function(m){return '<div class="item" data-name="'+e(m)+'"><span class="badge badge-w">fn</span><span>'+e(m)+'</span></div>';}).join('')+'</div></div></div>';
  }
  document.getElementById('widgets-list').innerHTML=html;
  var wKeys=Object.keys(D.widgets);
  var t=wKeys.reduce(function(s,k){return s+D.widgets[k].length;},0);
  document.getElementById('tc-widgets').textContent='('+wKeys.length+' &middot; '+t+')';
}
function tAcc(h){h.classList.toggle('open');}
document.querySelectorAll('.tab').forEach(function(b){b.addEventListener('click',function(){
  document.querySelectorAll('.tab').forEach(function(t){t.classList.remove('active');});
  document.querySelectorAll('section').forEach(function(s){s.classList.remove('active');});
  b.classList.add('active');document.getElementById(b.dataset.tab).classList.add('active');
  filterAll(document.getElementById('search').value);
});});
function filterAll(q){q=q.trim().toLowerCase();fG(q);fN(q);fW(q);upStats(q);}
function fG(q){var v=0;document.querySelectorAll('#globals-list .item').forEach(function(el){var m=!q||el.dataset.name.toLowerCase().indexOf(q)>=0;el.classList.toggle('hidden',!m);if(m)v++;});document.getElementById('globals-empty').style.display=v===0?'':'none';}
function fN(q){var v=0;document.querySelectorAll('#namespaces-list .accordion').forEach(function(acc){var nm=acc.dataset.ns.toLowerCase();var items=acc.querySelectorAll('.item');var any=false;items.forEach(function(el){var m=!q||el.dataset.name.toLowerCase().indexOf(q)>=0||nm.indexOf(q)>=0;el.classList.toggle('hidden',!m);if(m)any=true;});var show=!q||nm.indexOf(q)>=0||any;acc.classList.toggle('hidden',!show);if(show){v++;if(q)acc.querySelector('.ah').classList.add('open');}});document.getElementById('namespaces-empty').style.display=v===0?'':'none';}
function fW(q){var v=0;document.querySelectorAll('#widgets-list .accordion').forEach(function(acc){var wm=acc.dataset.widget.toLowerCase();var items=acc.querySelectorAll('.item');var any=false;items.forEach(function(el){var m=!q||el.dataset.name.toLowerCase().indexOf(q)>=0||wm.indexOf(q)>=0;el.classList.toggle('hidden',!m);if(m)any=true;});var show=!q||wm.indexOf(q)>=0||any;acc.classList.toggle('hidden',!show);if(show){v++;if(q)acc.querySelector('.ah').classList.add('open');}});document.getElementById('widgets-empty').style.display=v===0?'':'none';}
function upStats(q){var vG=document.querySelectorAll('#globals-list .item:not(.hidden)').length;var vN=document.querySelectorAll('#namespaces-list .item:not(.hidden)').length;var vW=document.querySelectorAll('#widgets-list .item:not(.hidden)').length;var nsKeys=Object.keys(D.namespaces);var wKeys=Object.keys(D.widgets);document.getElementById('stats').textContent=q?(vG+vN+vW)+' results for "'+q+'"':D.globals.length+' globals \u00b7 '+nsKeys.reduce(function(s,k){return s+D.namespaces[k].length;},0)+' ns items \u00b7 '+wKeys.reduce(function(s,k){return s+D.widgets[k].length;},0)+' methods';}
document.getElementById('search').addEventListener('input',function(ev){filterAll(ev.target.value);});
renderGlobals();renderNamespaces();renderWidgets();filterAll('');
</script>
</body>
</html>
'@

    $template `
        -replace '__VERSION__',  $version `
        -replace '__BUILD__',    $build `
        -replace '__SCANDATE__', $scanDate `
        -replace '__GLOBALS__',  $globalsJson `
        -replace '__NAMESPACES__', $namespacesJson `
        -replace '__WIDGETS__',  $widgetsJson
}

# --- Main ---------------------------------------------------------------------

# Resolve paths relative to the PowerShell working directory (not the .NET process root)
$InputFile  = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($InputFile)
$OutputFile = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputFile)

Write-Host "Parsing: $InputFile"
if (-not (Test-Path $InputFile)) {
    Write-Error "File not found: $InputFile"
    exit 1
}

try {
    $data = Parse-SavedVariables $InputFile
} catch {
    Write-Error $_
    exit 1
}

$meta = if ($data.ContainsKey('meta')) { $data['meta'] } else { @{} }
$g    = if ($data.ContainsKey('globals'))    { $data['globals'] }    else { @() }
$ns   = if ($data.ContainsKey('namespaces')) { $data['namespaces'] } else { @{} }
$w    = if ($data.ContainsKey('widgets'))    { $data['widgets'] }    else { @{} }

Write-Host "  Game version : $($meta['version']) (build $($meta['build']))"
Write-Host "  Scanned on   : $($meta['scanDate'])"
Write-Host "  Global fns   : $($g.Count)"
Write-Host "  Namespaces   : $($ns.Count)"
Write-Host "  Widget types : $($w.Count)"

$html    = Build-Html $data
$outPath = [System.IO.Path]::GetFullPath($OutputFile)
[System.IO.File]::WriteAllText($outPath, $html, [System.Text.Encoding]::UTF8)

Write-Host ""
Write-Host "[OK] Written to: $outPath" -ForegroundColor Green
Write-Host "  Open the HTML file in any browser."
