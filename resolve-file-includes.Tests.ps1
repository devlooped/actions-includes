$ErrorActionPreference = 'Stop'

$scriptPath = Join-Path $PSScriptRoot 'resolve-file-includes.ps1'
$passed = 0
$failed = 0

function Invoke-Test {
    param(
        [Parameter(Mandatory)]
        [string] $Name,
        [Parameter(Mandatory)]
        [scriptblock] $Body
    )

    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("actions-includes-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
    Push-Location $tempDir
    try {
        $env:RESOLVE_INCLUDE = '*.md'
        $env:RESOLVE_EXCLUDE = ''
        $env:RESOLVE_RECURSE = 'true'
        $env:RESOLVE_VALIDATE = 'true'

        & $Body $tempDir
        Write-Host "PASS: $Name" -ForegroundColor Green
        $script:passed++
    } catch {
        Write-Host "FAIL: $Name -> $($_.Exception.Message)" -ForegroundColor Red
        $script:failed++
    } finally {
        Pop-Location
        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item Env:RESOLVE_INCLUDE, Env:RESOLVE_EXCLUDE, Env:RESOLVE_RECURSE, Env:RESOLVE_VALIDATE -ErrorAction SilentlyContinue
    }
}

function Assert-Equal {
    param([string] $Expected, [string] $Actual, [string] $Message = '')
    $e = $Expected.Replace("`r`n", "`n").TrimEnd()
    $a = $Actual.Replace("`r`n", "`n").TrimEnd()
    if ($e -cne $a) {
        throw "Assertion failed $Message`nExpected:`n$e`nActual:`n$a"
    }
}

function Assert-Contains {
    param([string] $Needle, [string] $Haystack, [string] $Message = '')
    if (-not $Haystack.Contains($Needle)) {
        throw "Expected to find '$Needle' $Message`nIn:`n$Haystack"
    }
}

function Assert-NotContains {
    param([string] $Needle, [string] $Haystack, [string] $Message = '')
    if ($Haystack.Contains($Needle)) {
        throw "Expected NOT to find '$Needle' $Message`nIn:`n$Haystack"
    }
}

Invoke-Test 'Ignores fenced code blocks of any language and style' {
    param($dir)
    $doc = @'
# Docs

```markdown
<!-- include ../../../missing.md#usage -->
<!-- include ../../../footer.md -->
```

```html
<!-- include missing-html.md -->
```

```exclude
<!-- include missing-exclude.md -->
```

```
<!-- include missing-bare.md -->
```

~~~markdown
<!-- include missing-tilde.md -->
~~~

````markdown
```markdown
<!-- include missing-nested.md -->
```
````

- List item:

  ```markdown
  <!-- include missing-indented.md -->
  ```

> ```markdown
> <!-- include missing-quote.md -->
> ```
'@
    Set-Content -LiteralPath (Join-Path $dir 'doc.md') -Value $doc -Encoding UTF8
    & $scriptPath | Out-Null
    $actual = Get-Content -LiteralPath (Join-Path $dir 'doc.md') -Raw -Encoding UTF8
    Assert-Equal $doc $actual
}

Invoke-Test 'Ignores inline code spans including tables and multiple backticks' {
    param($dir)
    $doc = @'
# Docs

Nested includes and remote URL includes (`<!-- include https://... -->`) are resolved automatically.

| Feature | Notes |
| --- | --- |
| Readme | Supports `<!-- include -->` and `<!-- include ...#section -->` syntax. |

Use `` `<!-- include double.md -->` `` when wrapping literal backticks.
'@
    Set-Content -LiteralPath (Join-Path $dir 'doc.md') -Value $doc -Encoding UTF8
    & $scriptPath | Out-Null
    $actual = Get-Content -LiteralPath (Join-Path $dir 'doc.md') -Raw -Encoding UTF8
    Assert-Equal $doc $actual
}

Invoke-Test 'Resolves real includes outside code while keeping code examples intact' {
    param($dir)
    Set-Content -LiteralPath (Join-Path $dir 'part.md') -Value 'PART-BODY' -NoNewline -Encoding UTF8
    $doc = @'
Use `<!-- include part.md -->` inline.

```markdown
<!-- include part.md -->
```

Real include:
<!-- include part.md -->
'@
    Set-Content -LiteralPath (Join-Path $dir 'doc.md') -Value $doc -Encoding UTF8
    & $scriptPath | Out-Null
    $actual = (Get-Content -LiteralPath (Join-Path $dir 'doc.md') -Raw -Encoding UTF8).Replace("`r`n", "`n")

    Assert-Contains 'Use `<!-- include part.md -->` inline.' $actual
    Assert-Contains "``````markdown`n<!-- include part.md -->`n``````" $actual
    Assert-Contains "<!-- include part.md -->`nPART-BODY`n<!-- part.md -->" $actual

    # Second run is idempotent
    & $scriptPath | Out-Null
    $second = (Get-Content -LiteralPath (Join-Path $dir 'doc.md') -Raw -Encoding UTF8).Replace("`r`n", "`n")
    Assert-Equal $actual $second
}

Invoke-Test 'Handles inline triple-backtick code span, escaped backtick, and stray backtick' {
    param($dir)
    Set-Content -LiteralPath (Join-Path $dir 'real.md') -Value 'REAL-BODY' -Encoding UTF8
    $doc = @'
```inline``` should not open a fence, and \`escaped\` stays literal.

Stray ` backtick on its own paragraph.

<!-- include real.md -->
'@
    Set-Content -LiteralPath (Join-Path $dir 'doc.md') -Value $doc -Encoding UTF8
    & $scriptPath | Out-Null
    $actual = Get-Content -LiteralPath (Join-Path $dir 'doc.md') -Raw -Encoding UTF8
    Assert-Contains 'REAL-BODY' $actual
}

Invoke-Test 'Does not span across duplicate include occurrences and preserves dollar signs' {
    param($dir)
    Set-Content -LiteralPath (Join-Path $dir 'tokens.md') -Value 'Use $id$ and $100 literally.' -NoNewline -Encoding UTF8
    $doc = @'
First:
<!-- include tokens.md -->

Middle text must remain.

Second:
<!-- include tokens.md -->
OLD-BODY
<!-- tokens.md -->
'@
    Set-Content -LiteralPath (Join-Path $dir 'doc.md') -Value $doc -Encoding UTF8
    & $scriptPath | Out-Null
    $actual = (Get-Content -LiteralPath (Join-Path $dir 'doc.md') -Raw -Encoding UTF8).Replace("`r`n", "`n")

    Assert-Contains 'Middle text must remain.' $actual
    Assert-NotContains 'OLD-BODY' $actual
    $expected = @'
First:
<!-- include tokens.md -->
Use $id$ and $100 literally.
<!-- tokens.md -->

Middle text must remain.

Second:
<!-- include tokens.md -->
Use $id$ and $100 literally.
<!-- tokens.md -->
'@
    Assert-Equal $expected $actual
}

Invoke-Test 'Resolves fragment anchors and respects whole-file exclude' {
    param($dir)
    Set-Content -LiteralPath (Join-Path $dir 'sections.md') -Value "before`n<!-- #only -->`nTARGET`n<!-- #only -->`nafter" -NoNewline -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $dir 'doc.md') -Value '<!-- include sections.md#only -->' -Encoding UTF8
    Set-Content -LiteralPath (Join-Path $dir 'ignored.md') -Value "<!-- include missing.md -->`n<!-- exclude -->" -Encoding UTF8

    & $scriptPath | Out-Null
    $actual = (Get-Content -LiteralPath (Join-Path $dir 'doc.md') -Raw -Encoding UTF8).Replace("`r`n", "`n")
    Assert-Contains "<!-- include sections.md#only -->`n<!-- #only -->`nTARGET`n<!-- #only -->`n<!-- sections.md#only -->" $actual
    Assert-NotContains 'before' $actual
    Assert-NotContains 'after' $actual
}

Invoke-Test 'Directory include path fails validation cleanly instead of reading directory' {
    param($dir)
    New-Item -ItemType Directory -Path (Join-Path $dir 'sub') | Out-Null
    Set-Content -LiteralPath (Join-Path $dir 'doc.md') -Value '<!-- include sub -->' -Encoding UTF8
    $threw = $false
    try {
        & $scriptPath | Out-Null
    } catch {
        $threw = $true
        Assert-Contains 'not found' $_.Exception.Message
    }
    if (-not $threw) {
        throw 'Expected validation error for directory include target'
    }
}

Invoke-Test 'Empty include path outside code fails validation cleanly instead of reading directory' {
    param($dir)
    Set-Content -LiteralPath (Join-Path $dir 'doc.md') -Value '<!-- include -->' -Encoding UTF8
    $threw = $false
    try {
        & $scriptPath | Out-Null
    } catch {
        $threw = $true
        Assert-Contains 'not found' $_.Exception.Message
    }
    if (-not $threw) {
        throw 'Expected validation error for empty include directive'
    }
}

Invoke-Test 'Unclosed fenced code block masks through EOF' {
    param($dir)
    $doc = @'
```markdown
<!-- include missing-unclosed.md -->
'@
    Set-Content -LiteralPath (Join-Path $dir 'doc.md') -Value $doc -Encoding UTF8
    & $scriptPath | Out-Null
    $actual = Get-Content -LiteralPath (Join-Path $dir 'doc.md') -Raw -Encoding UTF8
    Assert-Equal $doc $actual
}

Write-Host "`nTotal: $passed passed, $failed failed"
if ($failed -gt 0) {
    exit 1
}
