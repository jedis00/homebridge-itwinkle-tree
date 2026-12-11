# Controls the iTwinkle 00684 50L Tree over its Bluetooth serial port.
#
# Every command is one 10 byte frame: FF <cmd> v1 v2 v3 v4 v5 v6 v7 v8
# FF only ever starts a frame, so no value byte may be FF.
# Color channels are 0 to 15. Brightness is 1 to 254.
# Byte values match the original iTwinkle Light 1.1.9 app and were tested on the tree.
#
# One command per run (connects, sends, disconnects):
#   powershell -ExecutionPolicy Bypass -File .\tree.ps1 red
#   powershell -ExecutionPolicy Bypass -File .\tree.ps1 color -R 15 -G 4 -B 0
#   powershell -ExecutionPolicy Bypass -File .\tree.ps1 dim -Brightness 120
#   powershell -ExecutionPolicy Bypass -File .\tree.ps1 cascading -Color purple
#   powershell -ExecutionPolicy Bypass -File .\tree.ps1 off
#
# Interactive (connects once, stays connected, type commands, "quit" to exit):
#   powershell -ExecutionPolicy Bypass -File .\tree.ps1 shell
#   tree> red
#   tree> dim -Brightness 60
#   tree> sparkling -Color teal
#
# Endless random color glides (press any key to stop after the current glide; its color is saved):
#   powershell -ExecutionPolicy Bypass -File .\tree.ps1 wander
#   powershell -ExecutionPolicy Bypass -File .\tree.ps1 wander -Brightness 80 -Steps 20 -StepMs 100
#   -Brightness  1 to 254, default 254 (full)
#   -Steps       points per glide, default 40
#   -StepMs      milliseconds between points, default 100 (so 40 x 100 = 4 second glides)
#
# Continuous rainbows (press any key to stop; the tree is then turned off):
#   powershell -ExecutionPolicy Bypass -File .\tree.ps1 rainbowflow
#   powershell -ExecutionPolicy Bypass -File .\tree.ps1 rainbowwipe -BulbMs 50
#   -BulbMs      milliseconds between single bulb frames, default 35; raise it if bulbs are missed
#
# Solid colors: red green blue yellow purple teal white orange pink, color
# Patterns:     fade cascading circular tiptoe sparkling rainbow steady multifunction
#               (fade, cascading, sparkling and steady accept -Color)
# Effects:      spin-redgreen spin-blueyellow spin-rainbow updown rise fall sparkle
#               burst spin-rainbow-rev spin-blueyellow-rev sparkle-burst spiral
# Other:        dim, patterncolor, shake, preview, bulb, rainbowbulbs, drag, wander, rainbowflow, rainbowwipe,
#               pause, resume, song, volume, off, raw, shell

param(
    [Parameter(Position = 0)]
    [string]$Command = 'help',

    # Color channels, 0 to 15 each. Used by the "color" command.
    [int]$R = 0,
    [int]$G = 0,
    [int]$B = 0,

    # Named color for patterns that accept one, and for "patterncolor".
    [string]$Color = '',

    # 1 to 254. Used by "dim", or sent after a solid color when given.
    [int]$Brightness = 254,

    # Built-in song number for the "song" command, 0 to 7.
    [int]$Index = 0,

    # Number of on/off blinks for the "bulb" command. 0 means just turn it on.
    [int]$Pulse = 0,

    # Speaker volume for the "volume" command, 0 to 30.
    [int]$Volume = 15,

    # Simulated finger drag for the "drag" command: number of points and milliseconds between them.
    [int]$Steps = 40,
    [int]$StepMs = 100,

    # Milliseconds between single bulb frames for rainbowflow and rainbowwipe. Raise it if bulbs are missed.
    [int]$BulbMs = 35,

    [string]$Port = 'COM3',

    # Space-separated hex bytes. Used by the "raw" command.
    [string]$Hex = ''
)

# Named colors as red, green, blue on the tree's 0 to 15 scale.
# The first seven are the app's pattern color buttons.
$namedColors = @{
    blue   = @(0, 0, 15)
    green  = @(0, 15, 0)
    red    = @(15, 0, 0)
    teal   = @(0, 15, 15)
    yellow = @(15, 15, 0)
    purple = @(15, 0, 15)
    white  = @(15, 15, 15)
    orange = @(15, 4, 0)
    pink   = @(15, 0, 6)
}

# Patterns from the app's Pattern screen for this tree, in screen order.
# Code is the command byte. Params are the first values the app sends after it.
# Colorable patterns are the ones the app shows color buttons for.
$patterns = [ordered]@{
    'fade'          = @{ Code = 0x21; Params = @(0x00, 0x00);             Colorable = $true;  Name = 'Fade In / Fade Out' }
    'cascading'     = @{ Code = 0x22; Params = @(0xFE, 0x0F);             Colorable = $true;  Name = 'Random Cascading' }
    'circular'      = @{ Code = 0x23; Params = @(0x00, 0x00);             Colorable = $false; Name = 'Circular Wave' }
    'tiptoe'        = @{ Code = 0x24; Params = @(0x00, 0x00);             Colorable = $false; Name = 'Tip-2-Toe Wave' }
    'sparkling'     = @{ Code = 0x25; Params = @(0xFE, 0x0F);             Colorable = $true;  Name = 'Random Sparkling' }
    'rainbow'       = @{ Code = 0x26; Params = @(0x00, 0x00);             Colorable = $false; Name = '3-light Rainbow Chasing' }
    'steady'        = @{ Code = 0x28; Params = @(0xFE, 0x0F, 0x0F, 0x0F); Colorable = $true;  Name = 'Steady' }
    'multifunction' = @{ Code = 0x27; Params = @(0x00, 0x00);             Colorable = $false; Name = 'Multi-Function' }
}

# Effects with the exact parameter byte the app's Tap Me buttons send.
# Names come from the Tap Me button artwork.
$effects = @{
    'spin-redgreen'       = @(0x10, 0x00)
    'spin-blueyellow'     = @(0x11, 0x00)
    'spin-rainbow'        = @(0x12, 0x00)
    'updown'              = @(0x13, 0x18)
    'rise'                = @(0x14, 0x00)
    'fall'                = @(0x15, 0x00)
    'sparkle'             = @(0x16, 0x00)
    'burst'               = @(0x19, 0x00)
    'spin-rainbow-rev'    = @(0x1B, 0x00)
    'spin-blueyellow-rev' = @(0x1C, 0x05)
    'sparkle-burst'       = @(0x1E, 0x04)
    'spiral'              = @(0x30, 0x00)
}

function Format-Bytes([byte[]]$Bytes) {
    return ($Bytes | ForEach-Object { $_.ToString('X2') }) -join ' '
}

function Limit-Value([int]$Value, [int]$Min, [int]$Max) {
    return [Math]::Max($Min, [Math]::Min($Max, $Value))
}

function New-Frame([int]$Cmd, [int[]]$Values) {
    $frame = New-Object byte[] 10
    $frame[0] = 0xFF
    $frame[1] = $Cmd
    for ($i = 0; $i -lt $Values.Length -and $i -lt 8; $i++) { $frame[2 + $i] = $Values[$i] }
    return ,$frame
}

# Solid color, set and saved: FF 28 FE blue green red 00 00 00 00
function New-SolidFrame([int]$Red, [int]$Green, [int]$Blue) {
    return New-Frame 0x28 @(0xFE, (Limit-Value $Blue 0 15), (Limit-Value $Green 0 15), (Limit-Value $Red 0 15))
}

# Pattern color: FF 01 level blue green red 00 00 00 00
# The app sends level 00 while Fade In / Fade Out is active and FE otherwise.
function New-PatternColorFrame([int[]]$Rgb, [int]$Level) {
    return New-Frame 0x01 @($Level, $Rgb[2], $Rgb[1], $Rgb[0])
}

# Dimmer: FF 04 level 00 00 00 00 00 00 00, level 1 to 254
function New-DimFrame([int]$Level) {
    return New-Frame 0x04 @(Limit-Value $Level 1 254)
}

# Color at a point on a color wheel of radius 1: hue from the angle, saturation from the
# distance to the center, full value. Returns red, green, blue on the tree's 0 to 15 scale.
function Get-WheelColor([double]$X, [double]$Y) {
    $sat = [Math]::Min(1.0, [Math]::Sqrt($X * $X + $Y * $Y))
    $hue = ([Math]::Atan2($Y, $X) * 180 / [Math]::PI + 360) % 360
    $c = $sat
    $hp = $hue / 60
    $xx = $c * (1 - [Math]::Abs(($hp % 2) - 1))
    switch ([int][Math]::Floor($hp)) {
        0 { $r1 = $c;  $g1 = $xx; $b1 = 0 }
        1 { $r1 = $xx; $g1 = $c;  $b1 = 0 }
        2 { $r1 = 0;   $g1 = $c;  $b1 = $xx }
        3 { $r1 = 0;   $g1 = $xx; $b1 = $c }
        4 { $r1 = $xx; $g1 = 0;   $b1 = $c }
        default { $r1 = $c; $g1 = 0; $b1 = $xx }
    }
    $m = 1 - $c
    return @([int][Math]::Round(($r1 + $m) * 15), [int][Math]::Round(($g1 + $m) * 15), [int][Math]::Round(($b1 + $m) * 15))
}

function Show-Help {
    Write-Host 'Solid colors: red green blue yellow purple teal white orange pink, color -R -G -B'
    Write-Host 'Patterns:     fade cascading circular tiptoe sparkling rainbow steady multifunction'
    Write-Host '              (fade, cascading, sparkling and steady accept -Color <name>)'
    Write-Host 'Effects:      spin-redgreen spin-blueyellow spin-rainbow updown rise fall sparkle'
    Write-Host '              burst spin-rainbow-rev spin-blueyellow-rev sparkle-burst spiral'
    Write-Host 'Other:        dim -Brightness 1..254, patterncolor -Color <name>,'
    Write-Host '              shake, preview -Color <name> or -R -G -B,'
    Write-Host '              bulb -Index 1..50 -Color <name> or -R -G -B [-Pulse N] (1 bottom, 50 top),'
    Write-Host '              rainbowbulbs -StepMs 100 (one-shot static rainbow, one bulb at a time),'
    Write-Host '              drag -Steps 40 -StepMs 100 (S across the color wheel),'
    Write-Host '              wander -Steps 40 -StepMs 100 -Brightness 254 (endless random glides; any key stops),'
    Write-Host '              rainbowflow -BulbMs 35 (rainbow flowing up the tree; any key stops and turns off),'
    Write-Host '              rainbowwipe -BulbMs 35 (paint, hold, fade wave, reversed; any key stops and turns off),'
    Write-Host '              pause, resume, song -Index 0..7, volume -Volume 0..30,'
    Write-Host '              off, raw -Hex "FF xx ..." (FF only as the first byte)'
    Write-Host '              shell (stay connected and type commands; quit to exit)'
    Write-Host 'Options:      -Port COM3'
}

# Builds the frames for one command.
# Returns a list of @{ Frame = byte[]; Wait = milliseconds }, or $null if nothing should be sent.
# $Opts holds R, G, B, Color, Brightness, BrightnessGiven, Index, Volume, Steps, StepMs and Hex.
function Get-Sends([string]$Cmd, [hashtable]$Opts) {
    $name = $Cmd.ToLower()
    $sends = New-Object System.Collections.ArrayList

    if ($namedColors.ContainsKey($name)) {
        $rgb = $namedColors[$name]
        [void]$sends.Add(@{ Frame = (New-SolidFrame $rgb[0] $rgb[1] $rgb[2]); Wait = 0 })
        if ($Opts.BrightnessGiven) {
            [void]$sends.Add(@{ Frame = (New-DimFrame $Opts.Brightness); Wait = 0 })
        }
    }
    elseif ($name -eq 'color') {
        [void]$sends.Add(@{ Frame = (New-SolidFrame $Opts.R $Opts.G $Opts.B); Wait = 0 })
        if ($Opts.BrightnessGiven) {
            [void]$sends.Add(@{ Frame = (New-DimFrame $Opts.Brightness); Wait = 0 })
        }
    }
    elseif ($patterns.Contains($name)) {
        $p = $patterns[$name]
        $level = if ($name -eq 'fade') { 0x00 } else { 0xFE }
        $colorKey = $Opts.Color.ToLower()
        if ($Opts.Color -ne '' -and $p.Colorable -and -not $namedColors.ContainsKey($colorKey)) {
            Write-Host ("Unknown color '$($Opts.Color)'. Colors: " + ($namedColors.Keys -join ' '))
            return $null
        }
        if ($Opts.Color -ne '' -and -not $p.Colorable) {
            Write-Host ("$($p.Name) uses its own colors and ignores -Color.")
        }

        if ($name -eq 'steady' -and $Opts.Color -ne '') {
            # Steady in a color is one solid color frame, the same as the color wheel sends.
            $rgb = $namedColors[$colorKey]
            [void]$sends.Add(@{ Frame = (New-SolidFrame $rgb[0] $rgb[1] $rgb[2]); Wait = 0 })
        }
        elseif ($Opts.Color -ne '' -and ($name -eq 'cascading' -or $name -eq 'sparkling')) {
            # These two accept the color in the pattern frame, FE blue green red, and start in it
            # with no default blue first. Tested on the tree.
            $rgb = $namedColors[$colorKey]
            [void]$sends.Add(@{ Frame = (New-Frame $p.Code @(0xFE, $rgb[2], $rgb[1], $rgb[0])); Wait = 0 })
        }
        elseif ($Opts.Color -ne '' -and $p.Colorable) {
            # Pattern, then the color at 0.5 s and again at 1 s, so it applies as soon as
            # the tree has switched patterns. Repeating the same color is harmless.
            $colorFrame = New-PatternColorFrame $namedColors[$colorKey] $level
            [void]$sends.Add(@{ Frame = (New-Frame $p.Code $p.Params); Wait = 500 })
            [void]$sends.Add(@{ Frame = $colorFrame; Wait = 500 })
            [void]$sends.Add(@{ Frame = $colorFrame; Wait = 0 })
        }
        elseif ($name -eq 'cascading' -or $name -eq 'sparkling') {
            # The app follows these two patterns with blue after half a second.
            [void]$sends.Add(@{ Frame = (New-Frame $p.Code $p.Params); Wait = 500 })
            [void]$sends.Add(@{ Frame = (New-PatternColorFrame $namedColors['blue'] 0xFE); Wait = 0 })
        }
        else {
            [void]$sends.Add(@{ Frame = (New-Frame $p.Code $p.Params); Wait = 0 })
        }
    }
    elseif ($name -eq 'patterncolor') {
        $key = $Opts.Color.ToLower()
        if (-not $namedColors.ContainsKey($key)) {
            Write-Host ('The patterncolor command needs -Color with one of: ' + ($namedColors.Keys -join ' '))
            return $null
        }
        [void]$sends.Add(@{ Frame = (New-PatternColorFrame $namedColors[$key] 0xFE); Wait = 0 })
    }
    elseif ($effects.ContainsKey($name)) {
        $e = $effects[$name]
        [void]$sends.Add(@{ Frame = (New-Frame $e[0] @($e[1])); Wait = 0 })
    }
    elseif ($name -eq 'drag') {
        # Simulates a finger dragging an S across the color wheel, like the app's My Color screen:
        # FF 18 previews while moving, then FF 28 with the last color when the finger lifts.
        # The wheel is modeled as hue around the circle and saturation from white at the center.
        $steps = Limit-Value $Opts.Steps 2 500
        $stepMs = Limit-Value $Opts.StepMs 0 5000
        $last = $null
        for ($i = 0; $i -lt $steps; $i++) {
            $t = $i / ($steps - 1)
            $x = 0.9 * [Math]::Sin(2 * [Math]::PI * $t)
            $y = 0.9 - 1.8 * $t
            $rgb = Get-WheelColor $x $y
            $values = @(0xFE, $rgb[2], $rgb[1], $rgb[0])
            $isLast = ($i -eq $steps - 1)
            [void]$sends.Add(@{ Frame = (New-Frame 0x18 $values); Wait = $(if ($isLast) { 0 } else { $stepMs }); NoGap = $true })
            $last = $rgb
        }
        [void]$sends.Add(@{ Frame = (New-SolidFrame $last[0] $last[1] $last[2]); Wait = 0 })
    }
    elseif ($name -eq 'bulb') {
        # One bulb: FF 06 <position> FE blue green red 00 00 00. Found in the app's hidden test panel.
        # -Index is the bulb number 1 to 50: 1 is the bottom of the tree, 50 the top.
        # The tree numbers them 0 to 49, so the frame carries Index minus 1.
        # Positions past 49 are not bulbs and disturbed other bulbs in testing, so they are refused.
        # -Color <name> or -R -G -B, -Pulse N blinks on and off N times.
        if ($Opts.Color -ne '') {
            $key = $Opts.Color.ToLower()
            if (-not $namedColors.ContainsKey($key)) {
                Write-Host ("Unknown color '$($Opts.Color)'. Colors: " + ($namedColors.Keys -join ' '))
                return $null
            }
            $rgb = $namedColors[$key]
        }
        else {
            $rgb = @($Opts.R, $Opts.G, $Opts.B)
        }
        if ($Opts.Index -lt 1 -or $Opts.Index -gt 50) {
            Write-Host 'The bulb command needs -Index 1 to 50 (1 is the bottom, 50 the top).'
            return $null
        }
        $bulbIndex = $Opts.Index - 1
        $onFrame = New-Frame 0x06 @($bulbIndex, 0xFE, (Limit-Value $rgb[2] 0 15), (Limit-Value $rgb[1] 0 15), (Limit-Value $rgb[0] 0 15))
        $offFrame = New-Frame 0x06 @($bulbIndex, 0xFE, 0, 0, 0)
        if ($Opts.Pulse -gt 0) {
            for ($n = 0; $n -lt $Opts.Pulse; $n++) {
                [void]$sends.Add(@{ Frame = $onFrame; Wait = 0 })
                [void]$sends.Add(@{ Frame = $offFrame; Wait = 0 })
            }
        }
        [void]$sends.Add(@{ Frame = $onFrame; Wait = 0 })
    }
    elseif ($name -eq 'rainbowbulbs') {
        # Paints a rainbow bulb by bulb, red at the bottom (bulb 1) to magenta at the top (bulb 50).
        # Starts from all bulbs off. Bulb frames are sent -StepMs apart, skipping the usual
        # 0.5 s gap, to test how fast the tree accepts bulb frames: a dark or wrong bulb means
        # its frame was dropped.
        # The tree needs time to switch from a solid color to single bulbs, so wait 1 s after "off".
        [void]$sends.Add(@{ Frame = (New-SolidFrame 0 0 0); Wait = 1000 })
        $stepMs = Limit-Value $Opts.StepMs 0 5000
        $firstFrame = $null
        for ($b = 0; $b -lt 50; $b++) {
            $h = ($b / 49) * 300 * [Math]::PI / 180
            $rgb = Get-WheelColor ([Math]::Cos($h)) ([Math]::Sin($h))
            $frame = New-Frame 0x06 @($b, 0xFE, $rgb[2], $rgb[1], $rgb[0])
            if ($b -eq 0) { $firstFrame = $frame }
            [void]$sends.Add(@{ Frame = $frame; Wait = $stepMs; NoGap = $true })
        }
        # Send bulb 1 again in case its frame arrived before the tree finished switching.
        [void]$sends.Add(@{ Frame = $firstFrame; Wait = 0; NoGap = $true })
    }
    elseif ($name -eq 'shake') {
        # What the app sends when you shake the phone or touch the Tap Me screen.
        [void]$sends.Add(@{ Frame = (New-Frame 0x13 @(0x00)); Wait = 0 })
    }
    elseif ($name -eq 'preview') {
        # Color wheel preview while dragging: FF 18 FE blue green red. Not saved by the tree.
        # Takes -Color <name>, or -R -G -B.
        if ($Opts.Color -ne '') {
            $key = $Opts.Color.ToLower()
            if (-not $namedColors.ContainsKey($key)) {
                Write-Host ("Unknown color '$($Opts.Color)'. Colors: " + ($namedColors.Keys -join ' '))
                return $null
            }
            $rgb = $namedColors[$key]
        }
        else {
            $rgb = @($Opts.R, $Opts.G, $Opts.B)
        }
        $previewValues = @(0xFE, (Limit-Value $rgb[2] 0 15), (Limit-Value $rgb[1] 0 15), (Limit-Value $rgb[0] 0 15))
        [void]$sends.Add(@{ Frame = (New-Frame 0x18 $previewValues); Wait = 0 })
    }
    elseif ($name -eq 'dim') {
        [void]$sends.Add(@{ Frame = (New-DimFrame $Opts.Brightness); Wait = 0 })
    }
    elseif ($name -eq 'pause') {
        [void]$sends.Add(@{ Frame = (New-Frame 0xDD @()); Wait = 0 })
    }
    elseif ($name -eq 'resume') {
        [void]$sends.Add(@{ Frame = (New-Frame 0xDE @()); Wait = 0 })
    }
    elseif ($name -eq 'song') {
        # Songs stored on the tree, in the app's order:
        # 0 Carol of the Bells, 1 Deck the Halls, 2 Ding Dong Merrily On High,
        # 3 Hark! The Herald Angels Sing, 4 Jingle Bells, 5 O Christmas Tree,
        # 6 We Wish You A Merry Christmas, 7 Christmas Compilation #1
        # Songs 0 to 6 are 0xD1 plus the number. The compilation is 0xDF.
        $songIndex = Limit-Value $Opts.Index 0 7
        $songCmd = if ($songIndex -eq 7) { 0xDF } else { 0xD1 + $songIndex }
        [void]$sends.Add(@{ Frame = (New-Frame $songCmd @()); Wait = 0 })
    }
    elseif ($name -eq 'volume') {
        # Speaker volume: FF DC level, 0 to 30. The app sends it twice, one second apart.
        $volumeFrame = New-Frame 0xDC @(Limit-Value $Opts.Volume 0 30)
        [void]$sends.Add(@{ Frame = $volumeFrame; Wait = 1000 })
        [void]$sends.Add(@{ Frame = $volumeFrame; Wait = 0 })
    }
    elseif ($name -eq 'off') {
        # Solid color with every channel at zero.
        [void]$sends.Add(@{ Frame = (New-SolidFrame 0 0 0); Wait = 0 })
    }
    elseif ($name -eq 'raw') {
        if ($Opts.Hex.Trim() -eq '') {
            Write-Host 'The raw command needs -Hex "FF xx ..."'
            return $null
        }
        try {
            $rawFrame = [byte[]]($Opts.Hex.Trim() -split '\s+' | ForEach-Object { [Convert]::ToByte($_, 16) })
        }
        catch {
            Write-Host 'The -Hex value must be space-separated hex bytes, for example "FF 23 00 00 00 00 00 00 00 00"'
            return $null
        }
        if (($rawFrame.Length -gt 1) -and (@($rawFrame[1..($rawFrame.Length - 1)]) -contains 0xFF)) {
            Write-Host 'Warning: FF appears after the first byte. The tree treats FF as the start of a new frame.'
        }
        [void]$sends.Add(@{ Frame = $rawFrame; Wait = 0 })
    }
    else {
        Show-Help
        return $null
    }

    return ,$sends
}

# Parses one typed line such as: cascading -Color red  or  raw -Hex "FF 23 00 00 00 00 00 00 00 00"
# Returns @{ Command = ...; Opts = @{...} }
function ConvertFrom-CommandLine([string]$Line) {
    $tokens = @([regex]::Matches($Line, '"[^"]*"|\S+') | ForEach-Object { $_.Value.Trim('"') })
    $opts = @{ R = 0; G = 0; B = 0; Color = ''; Brightness = 254; BrightnessGiven = $false; Index = 0; Pulse = 0; Volume = 15; Steps = 40; StepMs = 100; BulbMs = 35; Hex = '' }
    $cmd = ''
    $i = 0
    while ($i -lt $tokens.Count) {
        $t = $tokens[$i]
        if ($t.StartsWith('-') -and ($i + 1) -lt $tokens.Count) {
            $value = $tokens[$i + 1]
            switch ($t.Substring(1).ToLower()) {
                'r'          { $opts.R = [int]$value }
                'g'          { $opts.G = [int]$value }
                'b'          { $opts.B = [int]$value }
                'color'      { $opts.Color = $value }
                'brightness' { $opts.Brightness = [int]$value; $opts.BrightnessGiven = $true }
                'index'      { $opts.Index = [int]$value }
                'pulse'      { $opts.Pulse = [int]$value }
                'volume'     { $opts.Volume = [int]$value }
                'steps'      { $opts.Steps = [int]$value }
                'stepms'     { $opts.StepMs = [int]$value }
                'bulbms'     { $opts.BulbMs = [int]$value }
                'hex'        { $opts.Hex = $value }
                default      { Write-Host "Unknown option $t" }
            }
            $i += 2
        }
        else {
            if ($cmd -eq '') { $cmd = $t }
            $i += 1
        }
    }
    return @{ Command = $cmd; Opts = $opts }
}

# Connects to the tree, retrying a few times. On failure, throws a message that explains
# the likely cause instead of the raw Windows error.
function Open-Tree([string]$PortName) {
    $attempts = 3
    $lastError = $null
    for ($try = 1; $try -le $attempts; $try++) {
        # Baud rate is ignored by Bluetooth serial links but the class requires one.
        $serial = New-Object System.IO.Ports.SerialPort $PortName, 9600, 'None', 8, 'One'
        $serial.WriteTimeout = 5000
        try {
            $serial.Open()
            Start-Sleep -Milliseconds 1000
            return $serial
        }
        catch {
            $lastError = $_.Exception
            $serial.Dispose()
            if ($try -lt $attempts) {
                Write-Host ("Could not connect (attempt $try of $attempts). Retrying in 3 seconds...")
                Start-Sleep -Seconds 3
            }
        }
    }

    $msg = if ($lastError.InnerException) { $lastError.InnerException.Message } else { $lastError.Message }
    if ($msg -match 'semaphore timeout') {
        throw ("Could not reach the tree on $PortName. The tree accepts one connection at a time, so check that: " +
               "the iTwinkle app or your phone is not connected to it (turn off the phone's Bluetooth or close the app), " +
               "the tree is switched on, and it is within Bluetooth range.")
    }
    elseif ($msg -match 'does not exist') {
        throw ("$PortName does not exist. Check the tree's outgoing COM port in Bluetooth settings, then use -Port.")
    }
    elseif ($msg -match 'denied') {
        throw ("$PortName is in use by another program on this PC. Close any other tree.ps1 window or serial tool.")
    }
    throw ("Could not connect to $PortName" + ": " + $msg)
}

# The tree acts on only one of two frames that arrive close together, so every
# frame waits until at least this long after the previous one. Frames marked NoGap
# (single bulb and preview streams) skip this, except right after a normal command.
$minGapMs = 500
# Coming out of a single bulb (06) or preview (18) stream, the tree needs longer before it
# accepts a normal command; at 0.5 s a pattern sent right after a rainbow was dropped.
$streamExitGapMs = 1000
$script:lastSend = [DateTime]::MinValue
$script:lastCmd = -1

# Waits as long as the tree needs before the next frame.
function Wait-ForGap([bool]$NoGap) {
    $inStream = ($script:lastCmd -eq 0x06) -or ($script:lastCmd -eq 0x18)
    $gap = 0
    if (-not $NoGap) {
        $gap = if ($inStream) { $streamExitGapMs } else { $minGapMs }
    }
    elseif (($script:lastCmd -ge 0) -and -not $inStream) {
        # A stream frame right after a normal command still needs the normal gap.
        $gap = $minGapMs
    }
    $elapsed = ([DateTime]::Now - $script:lastSend).TotalMilliseconds
    if ($elapsed -lt $gap) { Start-Sleep -Milliseconds ([int]($gap - $elapsed)) }
}

function Send-Frames($Serial, $Sends) {
    foreach ($s in $Sends) {
        $frame = [byte[]]$s.Frame
        Wait-ForGap ([bool]$s.NoGap)
        $Serial.Write($frame, 0, $frame.Length)
        $script:lastSend = [DateTime]::Now
        $script:lastCmd = $frame[1]
        Write-Host ("Sent: " + (Format-Bytes $frame))
        if ($s.Wait -gt 0) { Start-Sleep -Milliseconds $s.Wait }
    }
}

# Glides endlessly between random colors on the color wheel, like a finger wandering over
# the app's My Color wheel. Each new color is at least 60 degrees of hue away from the last,
# so it is never the same or a near match. Runs at full brightness unless -Brightness
# 1 to 254 is given. Press any key to stop; the current glide finishes and its color is
# then saved with FF 28. Returns the serial port, which may be new after a reconnect.
function Start-Wander($Serial, [hashtable]$Opts) {
    $steps = Limit-Value $Opts.Steps 2 500
    $stepMs = Limit-Value $Opts.StepMs 0 5000
    $rand = New-Object System.Random
    # Colors stay on the rim of the wheel (full saturation) and glides travel around the rim,
    # so every color on the way is fully intense with no white mixed in.
    $hue = $rand.NextDouble() * 360
    $current = Get-WheelColor ([Math]::Cos($hue * [Math]::PI / 180)) ([Math]::Sin($hue * [Math]::PI / 180))
    # Wander sets the dimmer first. -Brightness defaults to 254 (full) in both single-command and shell mode.
    $level = Limit-Value $Opts.Brightness 1 254
    Send-Frames $Serial @(@{ Frame = (New-DimFrame $level); Wait = 0 })
    Write-Host 'Wandering. Press any key to stop.'
    while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }

    $stop = $false
    while (-not $stop) {
        do {
            $newHue = $rand.NextDouble() * 360
            $diff = [Math]::Abs($newHue - $hue) % 360
            if ($diff -gt 180) { $diff = 360 - $diff }
        } while ($diff -lt 60)
        # Signed shortest way around the rim from the current hue to the new one.
        $delta = (($newHue - $hue + 540) % 360) - 180
        $target = Get-WheelColor ([Math]::Cos($newHue * [Math]::PI / 180)) ([Math]::Sin($newHue * [Math]::PI / 180))
        $hueNames = @('red', 'orange', 'yellow', 'yellow-green', 'green', 'spring green',
                      'cyan', 'sky blue', 'blue', 'violet', 'magenta', 'pink')
        $hueName = $hueNames[[int][Math]::Floor((($newHue + 15) % 360) / 30)]
        Write-Host ("Gliding to {0} (R {1} G {2} B {3})" -f $hueName, $target[0], $target[1], $target[2])

        for ($i = 1; $i -le $steps; $i++) {
            $t = $i / $steps
            $h = ($hue + $delta * $t) * [Math]::PI / 180
            $current = Get-WheelColor ([Math]::Cos($h)) ([Math]::Sin($h))
            $frame = [byte[]](New-Frame 0x18 @(0xFE, $current[2], $current[1], $current[0]))
            Wait-ForGap $true
            try {
                $Serial.Write($frame, 0, $frame.Length)
            }
            catch {
                Write-Host ("Connection lost (" + $_.Exception.Message + "). Reconnecting...")
                try {
                    if ($Serial.IsOpen) { $Serial.Close() }
                    $Serial.Dispose()
                    $Serial = Open-Tree $Port
                }
                catch {
                    Write-Host ("ERROR: " + $_.Exception.Message + ". Stopping.")
                    return $Serial
                }
            }
            $script:lastSend = [DateTime]::Now
            $script:lastCmd = 0x18
            if ($stepMs -gt 0) { Start-Sleep -Milliseconds $stepMs }
            if (-not $stop -and [Console]::KeyAvailable) {
                # Finish this glide so the saved color is the vivid target, not an in-between one.
                [void][Console]::ReadKey($true)
                $stop = $true
                Write-Host 'Finishing this glide, then stopping...'
            }
        }
        $hue = $newHue
    }

    # Save where it stopped, the way the app does when the finger lifts.
    try {
        Send-Frames $Serial @(@{ Frame = (New-SolidFrame $current[0] $current[1] $current[2]); Wait = 0 })
    }
    catch {
        Write-Host ("ERROR: " + $_.Exception.Message)
    }
    Write-Host 'Stopped.'
    return $Serial
}

# Sends one stream frame (single bulb), reconnecting once if the link dropped.
# Uses and updates $script:streamSerial. Returns $false if the tree cannot be reached.
function Write-StreamFrame([byte[]]$Frame) {
    Wait-ForGap $true
    try {
        $script:streamSerial.Write($Frame, 0, $Frame.Length)
    }
    catch {
        Write-Host ("Connection lost (" + $_.Exception.Message + "). Reconnecting...")
        try {
            if ($script:streamSerial.IsOpen) { $script:streamSerial.Close() }
            $script:streamSerial.Dispose()
            $script:streamSerial = Open-Tree $Port
            $script:streamSerial.Write($Frame, 0, $Frame.Length)
        }
        catch {
            Write-Host ("ERROR: " + $_.Exception.Message + ". Stopping.")
            return $false
        }
    }
    $script:lastSend = [DateTime]::Now
    $script:lastCmd = $Frame[1]
    return $true
}

# Red, green, blue on 0 to 15 for a hue in degrees at full saturation.
function Get-HueColor([double]$Hue) {
    $h = $Hue * [Math]::PI / 180
    return Get-WheelColor ([Math]::Cos($h)) ([Math]::Sin($h))
}

function New-BulbFrame([int]$Position, [int[]]$Rgb) {
    return New-Frame 0x06 @($Position, 0xFE, $Rgb[2], $Rgb[1], $Rgb[0])
}

# True (and consumes the key) when a key has been pressed.
function Test-StopKey {
    if ([Console]::KeyAvailable) {
        [void][Console]::ReadKey($true)
        return $true
    }
    return $false
}

# Sets the dimmer, turns the tree off and waits for it to switch to single bulb mode.
function Start-BulbMode($Opts) {
    Send-Frames $script:streamSerial @(
        @{ Frame = (New-DimFrame (Limit-Value $Opts.Brightness 1 254)); Wait = 0 },
        @{ Frame = (New-SolidFrame 0 0 0); Wait = 1000 }
    )
}

# Turns the tree off after a rainbow, the same as the Homebridge plugin.
function Stop-BulbMode {
    try { Send-Frames $script:streamSerial @(@{ Frame = (New-SolidFrame 0 0 0); Wait = 0 }) }
    catch { Write-Host ("ERROR: " + $_.Exception.Message) }
    Write-Host 'Stopped; tree turned off.'
}

# A full rainbow around all 50 bulbs, flowing up the tree 2 bulbs per pass, until a key is
# pressed. Returns the serial port, which may be new after a reconnect.
function Start-RainbowFlow($Serial, [hashtable]$Opts) {
    $script:streamSerial = $Serial
    $bulbMs = Limit-Value $Opts.BulbMs 15 200
    Start-BulbMode $Opts
    Write-Host 'Rainbow flowing. Press any key to stop.'
    while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }
    $offset = 0
    $first = $true
    $stop = $false
    while (-not $stop) {
        for ($b = 0; $b -lt 50; $b++) {
            $hue = ((($b - $offset) / 50 * 360) % 360 + 360) % 360
            $frame = [byte[]](New-BulbFrame $b (Get-HueColor $hue))
            if (-not (Write-StreamFrame $frame)) { return $script:streamSerial }
            Start-Sleep -Milliseconds $bulbMs
            if ($first) {
                # The first bulb can arrive before the tree finishes switching modes.
                [void](Write-StreamFrame $frame)
                Start-Sleep -Milliseconds $bulbMs
                $first = $false
            }
            if (Test-StopKey) { $stop = $true; break }
        }
        $offset = ($offset + 2) % 50
    }
    Stop-BulbMode
    return $script:streamSerial
}

# Paints the rainbow bulb by bulb from the bottom (red) to the top, holds it 3 s, fades it out
# as a wave from the bottom up, then the same reversed (red at the top, from the top down).
# Repeats until a key is pressed. Returns the serial port, which may be new after a reconnect.
function Start-RainbowWipe($Serial, [hashtable]$Opts) {
    $script:streamSerial = $Serial
    $bulbMs = Limit-Value $Opts.BulbMs 15 200
    $fadeLevels = @(0.7, 0.45, 0.25, 0.1, 0)
    Start-BulbMode $Opts
    Write-Host 'Rainbow wiping. Press any key to stop.'
    while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }
    $first = $true
    $reverse = $false
    while ($true) {
        $order = if ($reverse) { 49..0 } else { 0..49 }
        $colors = @{}
        foreach ($b in 0..49) {
            $pos = if ($reverse) { 49 - $b } else { $b }
            $colors[$b] = Get-HueColor ($pos / 49 * 300)
        }

        # Paint, then a clean-up pass so a dropped frame does not leave a gap.
        foreach ($pass in 1..2) {
            foreach ($b in $order) {
                $frame = [byte[]](New-BulbFrame $b $colors[$b])
                if (-not (Write-StreamFrame $frame)) { return $script:streamSerial }
                Start-Sleep -Milliseconds $bulbMs
                if ($first) {
                    [void](Write-StreamFrame $frame)
                    Start-Sleep -Milliseconds $bulbMs
                    $first = $false
                }
                if (Test-StopKey) { Stop-BulbMode; return $script:streamSerial }
            }
        }

        # Hold.
        for ($w = 0; $w -lt 30; $w++) {
            Start-Sleep -Milliseconds 100
            if (Test-StopKey) { Stop-BulbMode; return $script:streamSerial }
        }

        # Fade as a wave: each bulb steps down through the levels, the next one step behind.
        $steps = $fadeLevels.Count
        for ($tick = 0; $tick -lt (50 + $steps - 1); $tick++) {
            $lo = [Math]::Max(0, $tick - $steps + 1)
            $hi = [Math]::Min($tick, 49)
            for ($i = $lo; $i -le $hi; $i++) {
                $b = $order[$i]
                $f = $fadeLevels[$tick - $i]
                $rgb = @($colors[$b] | ForEach-Object { [int][Math]::Round($_ * $f) })
                if (-not (Write-StreamFrame ([byte[]](New-BulbFrame $b $rgb)))) { return $script:streamSerial }
                Start-Sleep -Milliseconds $bulbMs
            }
            if (Test-StopKey) { Stop-BulbMode; return $script:streamSerial }
        }

        # Clean-up pass: every bulb off again.
        foreach ($b in $order) {
            if (-not (Write-StreamFrame ([byte[]](New-BulbFrame $b @(0, 0, 0))))) { return $script:streamSerial }
            Start-Sleep -Milliseconds $bulbMs
        }
        $reverse = -not $reverse
    }
}

# Runs one of the continuous commands. Returns the serial port, which may be new after a reconnect.
function Invoke-Continuous([string]$Name, $Serial, [hashtable]$Opts) {
    switch ($Name) {
        'wander' { return Start-Wander $Serial $Opts }
        'rainbowflow' { return Start-RainbowFlow $Serial $Opts }
        'rainbowwipe' { return Start-RainbowWipe $Serial $Opts }
    }
}
$continuous = @('wander', 'rainbowflow', 'rainbowwipe')

if ($Command.ToLower() -eq 'shell') {
    Write-Host "Connecting to $Port..."
    try {
        $serial = Open-Tree $Port
    }
    catch {
        Write-Host ("ERROR: " + $_.Exception.Message)
        exit 1
    }
    Write-Host 'Connected. Type a command, help for the list, or quit to exit.'
    try {
        while ($true) {
            $line = Read-Host 'tree'
            if ($null -eq $line) { break }
            $line = $line.Trim()
            if ($line -eq '') { continue }
            if ($line -match '^(quit|exit)$') { break }

            $parsed = ConvertFrom-CommandLine $line
            if ($parsed.Command.ToLower() -eq 'shell') { continue }
            if ($continuous -contains $parsed.Command.ToLower()) {
                if (-not $serial.IsOpen) {
                    try { $serial = Open-Tree $Port }
                    catch { Write-Host ("ERROR: " + $_.Exception.Message); continue }
                }
                try {
                    $serial = Invoke-Continuous $parsed.Command.ToLower() $serial $parsed.Opts
                }
                catch {
                    Write-Host ("ERROR: " + $_.Exception.Message + ". Type the command again to retry.")
                }
                continue
            }
            $sends = Get-Sends $parsed.Command $parsed.Opts
            if ($null -eq $sends) { continue }

            try {
                if (-not $serial.IsOpen) { throw 'Port closed' }
                Send-Frames $serial $sends
            }
            catch {
                # The Bluetooth link can drop if the tree is switched off or goes out of range.
                Write-Host ("Connection lost (" + $_.Exception.Message + "). Reconnecting...")
                try {
                    if ($serial.IsOpen) { $serial.Close() }
                    $serial.Dispose()
                    $serial = Open-Tree $Port
                    Send-Frames $serial $sends
                }
                catch {
                    Write-Host ("ERROR: " + $_.Exception.Message + ". Type the command again to retry.")
                }
            }
        }
    }
    finally {
        if ($serial -and $serial.IsOpen) { $serial.Close() }
        if ($serial) { $serial.Dispose() }
        Write-Host 'Disconnected.'
    }
    exit 0
}

if ($continuous -contains $Command.ToLower()) {
    try {
        $serial = Open-Tree $Port
        $serial = Invoke-Continuous $Command.ToLower() $serial @{ Steps = $Steps; StepMs = $StepMs; BulbMs = $BulbMs; Brightness = $Brightness }
        Start-Sleep -Milliseconds 500
    }
    catch {
        Write-Host ("ERROR: " + $_.Exception.Message)
        exit 1
    }
    finally {
        if ($serial -and $serial.IsOpen) { $serial.Close() }
        if ($serial) { $serial.Dispose() }
    }
    exit 0
}

$sends = Get-Sends $Command @{
    R = $R; G = $G; B = $B; Color = $Color
    Brightness = $Brightness; BrightnessGiven = $PSBoundParameters.ContainsKey('Brightness')
    Index = $Index; Pulse = $Pulse; Volume = $Volume; Steps = $Steps; StepMs = $StepMs; Hex = $Hex
}
# Help exits 0; an unknown command or invalid options exit 1.
if ($null -eq $sends) {
    if ($Command.ToLower() -eq 'help') { exit 0 }
    exit 1
}

try {
    $serial = Open-Tree $Port
    Send-Frames $serial $sends
    # Give the link time to deliver the bytes before the port closes.
    Start-Sleep -Milliseconds 500
}
catch {
    Write-Host ("ERROR: " + $_.Exception.Message)
    exit 1
}
finally {
    if ($serial -and $serial.IsOpen) { $serial.Close() }
    if ($serial) { $serial.Dispose() }
}
