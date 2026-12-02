function Get-MedicalPptCollageRoute {
    param([Parameter(Mandatory = $true)] [int]$SlideCount)

    if ($SlideCount -lt 2) {
        throw "LOCAL_FALLBACK: collage requires at least two slides; got $SlideCount."
    }

    if ($SlideCount -le 30) {
        return [pscustomobject]@{
            layout = 'layout2'
            group_size = 2
            rule = 'slides<=30'
            teacher_style = 'layout2-with-odd-tail-3-2-hybrid'
        }
    }
    if ($SlideCount -le 45) {
        return [pscustomobject]@{
            layout = 'layout3-2'
            group_size = 3
            rule = '31<=slides<=45'
            teacher_style = 'layout3-2-native-geometry'
        }
    }
    return [pscustomobject]@{
        layout = 'layout5'
        group_size = 5
        rule = 'slides>=46'
        teacher_style = 'layout5-native-geometry'
    }
}
