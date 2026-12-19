function Protect-FencedCodeBlocks {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Content,
        [Parameter(Mandatory)]
        [string] $MaskPrefix,
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]] $Masked
    )

    $sb = [System.Text.StringBuilder]::new($Content.Length)
    $openChar = $null
    $openLen = 0
    $openBlock = $null

    foreach ($lineMatch in [regex]::Matches($Content, '[^\r\n]*(?:\r?\n|$)')) {
        if ($lineMatch.Length -eq 0) {
            continue
        }

        $lineWithEol = $lineMatch.Value
        $line = $lineWithEol -replace '\r?\n$', ''
        $eol = $lineWithEol.Substring($line.Length)

        if ($null -eq $openChar) {
            if ($line -match '^([ \t]*(?:>[ \t]*)*)([`~]{3,})(.*)$') {
                $fence = $Matches[2]
                $info = $Matches[3]
                # CommonMark backtick fences cannot contain backticks in the info string;
                # otherwise it is an inline code span (e.g. ```foo```) on a single line.
                if ($fence[0] -ne '`' -or -not $info.Contains('`')) {
                    $openChar = $fence[0]
                    $openLen = $fence.Length
                    $openBlock = [System.Text.StringBuilder]::new($lineWithEol)
                    continue
                }
            }

            [void]$sb.Append($lineWithEol)
        } else {
            if ($line -match '^[ \t]*(?:>[ \t]*)*([`~]{3,})[ \t]*$' -and
                $Matches[1][0] -eq $openChar -and
                $Matches[1].Length -ge $openLen) {
                [void]$openBlock.Append($line)
                $index = $Masked.Count
                [void]$Masked.Add($openBlock.ToString())
                [void]$sb.Append("$MaskPrefix$index -->$eol")
                $openChar = $null
                $openLen = 0
                $openBlock = $null
            } else {
                [void]$openBlock.Append($lineWithEol)
            }
        }
    }

    # Unclosed fence masks through EOF (CommonMark-style).
    if ($null -ne $openBlock) {
        $index = $Masked.Count
        [void]$Masked.Add($openBlock.ToString())
        [void]$sb.Append("$MaskPrefix$index -->")
    }

    return $sb.ToString()
}

function Protect-InlineCodeSpans {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Content,
        [Parameter(Mandatory)]
        [string] $MaskPrefix,
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]] $Masked
    )

    $sb = [System.Text.StringBuilder]::new($Content.Length)
    $len = $Content.Length
    $i = 0

    while ($i -lt $len) {
        $c = $Content[$i]
        if ($c -eq '\') {
            if ($i + 1 -lt $len) {
                [void]$sb.Append($Content, $i, 2)
                $i += 2
            } else {
                [void]$sb.Append($c)
                $i++
            }
            continue
        }

        if ($c -eq '`') {
            $tickEnd = $i
            while ($tickEnd -lt $len -and $Content[$tickEnd] -eq '`') {
                $tickEnd++
            }
            $tickLen = $tickEnd - $i

            $closeStart = -1
            $closeEnd = -1
            $k = $tickEnd
            while ($k -lt $len) {
                $kc = $Content[$k]
                if ($kc -eq '`') {
                    $runEnd = $k
                    while ($runEnd -lt $len -and $Content[$runEnd] -eq '`') {
                        $runEnd++
                    }
                    if (($runEnd - $k) -eq $tickLen) {
                        $closeStart = $k
                        $closeEnd = $runEnd
                        break
                    }
                    $k = $runEnd
                    continue
                }

                if ($kc -eq "`r" -or $kc -eq "`n") {
                    # Inline code spans cannot cross a blank line (paragraph break).
                    $next = if ($kc -eq "`r" -and ($k + 1) -lt $len -and $Content[$k + 1] -eq "`n") { $k + 2 } else { $k + 1 }
                    while ($next -lt $len -and ($Content[$next] -eq ' ' -or $Content[$next] -eq "`t")) {
                        $next++
                    }
                    if ($next -lt $len -and ($Content[$next] -eq "`r" -or $Content[$next] -eq "`n")) {
                        break
                    }
                    $k = $next
                    continue
                }

                $k++
            }

            if ($closeStart -ne -1) {
                $index = $Masked.Count
                [void]$Masked.Add($Content.Substring($i, $closeEnd - $i))
                [void]$sb.Append("$MaskPrefix$index -->")
                $i = $closeEnd
            } else {
                [void]$sb.Append($Content, $i, $tickLen)
                $i = $tickEnd
            }
            continue
        }

        $nextSpecial = $Content.IndexOfAny(@([char]'\', [char]'`'), $i)
        if ($nextSpecial -eq -1) {
            [void]$sb.Append($Content, $i, $len - $i)
            break
        }

        [void]$sb.Append($Content, $i, $nextSpecial - $i)
        $i = $nextSpecial
    }

    return $sb.ToString()
}

$include = $env:RESOLVE_INCLUDE ?? '*.md'
$exclude = $env:RESOLVE_EXCLUDE ?? $null
$recurse = [bool]::Parse($env:RESOLVE_RECURSE ?? "true")
$validate = [bool]::Parse($env:RESOLVE_VALIDATE ?? "true")

Write-Output "Include: $include"
Write-Output "Exclude: $exclude"

$files = if ($recurse) {
  Get-ChildItem -Include $include -Exclude $exclude -Recurse
} else {
  Get-ChildItem -Include $include -Exclude $exclude
}

foreach ($file in $files) {
    Write-Output "Processing $file"
    $content = ((Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8) ?? '').Trim()
    if ($content.StartsWith('<!-- exclude -->') -or $content.EndsWith('<!-- exclude -->')) {
        Write-Output "Excluding $file"
        continue
    }

    # Mask fenced code blocks and inline code spans so their content is not processed.
    # This allows documenting include syntax without resolving or validating it.
    $maskPrefix = "<!-- __EXCLUDE_BLOCK_$([guid]::NewGuid().ToString('N'))_"
    $maskedBlocks = [System.Collections.Generic.List[string]]::new()
    $content = Protect-FencedCodeBlocks -Content $content -MaskPrefix $maskPrefix -Masked $maskedBlocks
    $content = Protect-InlineCodeSpans -Content $content -MaskPrefix $maskPrefix -Masked $maskedBlocks

    $replacements = [ordered]@{}
    foreach ($match in [regex]::Matches($content, '<!--\s?include (.*?)\s?-->')) {
        $includedPath = $match.Groups[1].Value.Trim()
        $fragment = $null
        if ($includedPath.Contains('#')) {
            $fragment = '#' + $includedPath.Split('#', 2)[1]
            $includedPath = $includedPath.Substring(0, $includedPath.IndexOf('#'))
        }

        $isuri = [uri]::IsWellFormedUriString($includedPath, 'Absolute')
        $includedFullPath = if (-not $isuri -and -not [string]::IsNullOrWhiteSpace($includedPath)) {
            Join-Path $file.DirectoryName -ChildPath $includedPath
        } else {
            $null
        }

        if ($isuri -or ($includedFullPath -and (Test-Path -LiteralPath $includedFullPath -PathType Leaf))) {
            $includeContent = if ($isuri) {
                (Invoke-RestMethod $includedPath) ?? ''
            } else {
                (Get-Content -LiteralPath $includedFullPath -Raw -Encoding UTF8) ?? ''
            }

            # Resolve fragment specifier if present
            if ($fragment) {
                $anchor = "<!-- $fragment -->"
                $start = $includeContent.IndexOf($anchor)
                if ($start -eq -1) {
                    if ($validate) {
                        Write-Error "Referenced anchor $fragment not found in $includedPath"
                    } else {
                        Write-Warning "Referenced anchor $fragment not found in $includedPath"
                    }
                    continue
                }
                $includeContent = $includeContent.Substring($start)
                $end = $includeContent.IndexOf($anchor, $anchor.Length)
                if ($end -ne -1) {
                    $includeContent = $includeContent.Substring(0, $end + $anchor.Length)
                }
            }
            # TODO: disable nested includes until we can properly support that scenario, and nested excludes
            $includeContent = $includeContent -replace '<!--\s?include ','<!-- ' -replace '<!-- exclude -->', ''
            # see if we already have a section we previously replaced
            $escapedTarget = [regex]::Escape("$includedPath$fragment")
            $existingRegex = "<!--\s?include $escapedTarget\s?-->(?:(?:(?!<!--\s?include $escapedTarget\s?-->)[\s\S])*?<!-- $escapedTarget -->)?"
            $replacement = "<!-- include $includedPath$fragment -->`n$includeContent`n<!-- $includedPath$fragment -->"
            $replacements[$existingRegex] = $replacement
        } else {
            if ($validate) {
                Write-Error "Included file $includedPath in $($file.Name) not found" 
            } else {
                Write-Warning "Included file $includedPath in $($file.Name) not found" 
            }
        }
    }

    if ($replacements.Count -gt 0) {
        foreach ($replacement in $replacements.GetEnumerator()) {
            $value = $replacement.Value
            $content = [regex]::Replace($content, $replacement.Key, { param($m) $value })
        }
    }

    # Restore masked code blocks and inline code spans
    for ($i = $maskedBlocks.Count - 1; $i -ge 0; $i--) {
        $content = $content.Replace("$maskPrefix$i -->", $maskedBlocks[$i])
    }

    if ($replacements.Count -gt 0) {
        $content = $content.TrimEnd()
        $actual = ((Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8) ?? '').TrimEnd()
        
        if ($content -ne $actual) {
            Set-Content -LiteralPath $file.FullName -Value $content -Encoding UTF8
            Write-Output "Updated $($file.Name)"
        }
    }
}
