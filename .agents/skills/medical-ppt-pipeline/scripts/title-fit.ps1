function Get-PhotoCraftTitleFontSize {
    param(
        [Parameter(Mandatory = $true)] [string]$Text,
        [string]$FontName = 'FangSong',
        [int]$MaxWidth = 1000,
        [int]$MaxSize = 48,
        [int]$MinSize = 24
    )

    Add-Type -AssemblyName System.Drawing
    $bitmap = [Drawing.Bitmap]::new(1, 1)
    $graphics = [Drawing.Graphics]::FromImage($bitmap)
    $format = [Drawing.StringFormat]::GenericTypographic.Clone()
    $format.FormatFlags = $format.FormatFlags -bor [Drawing.StringFormatFlags]::MeasureTrailingSpaces -bor [Drawing.StringFormatFlags]::NoWrap
    try {
        for ($size = $MaxSize; $size -ge $MinSize; $size--) {
            $font = [Drawing.Font]::new($FontName, $size, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
            try {
                $width = $graphics.MeasureString($Text, $font, [int]::MaxValue, $format).Width
            }
            finally { $font.Dispose() }
            if ($width -le $MaxWidth) { return [int]$size }
        }

        # 极端长标题继续按比例缩放，最低16px，确保PhotoCraft文本框不主动折成第二行。
        $minFont = [Drawing.Font]::new($FontName, $MinSize, [Drawing.FontStyle]::Regular, [Drawing.GraphicsUnit]::Pixel)
        try {
            $minWidth = $graphics.MeasureString($Text, $minFont, [int]::MaxValue, $format).Width
        }
        finally { $minFont.Dispose() }
        return [math]::Max(16, [int][math]::Floor($MinSize * $MaxWidth / $minWidth))
    }
    finally {
        $format.Dispose()
        $graphics.Dispose()
        $bitmap.Dispose()
    }
}

function Get-PhotoCraftVerticalTitleFontSize {
    param(
        [Parameter(Mandatory = $true)] [string]$Text,
        [int]$MaxHeight = 1400,
        [int]$MaxSize = 48,
        [int]$MinSize = 20
    )

    $characterCount = [math]::Max(1, $Text.ToCharArray().Count)
    # PhotoCraft's newline leading is about 1.18x the font size. Keep a small
    # safety margin so long filenames stay in one vertical column.
    $size = [int][math]::Floor($MaxHeight / ($characterCount * 1.18))
    return [math]::Max($MinSize, [math]::Min($MaxSize, $size))
}
