# Download public test assets once; retrieval and evaluation then run offline.
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path $PSScriptRoot -Parent
$skimage = 'https://raw.githubusercontent.com/scikit-image/scikit-image/v0.24.0/skimage/data'
$torchvision = 'https://raw.githubusercontent.com/pytorch/vision/v0.22.0/gallery/assets'

function Get-TestAsset($url, $directory, $name) {
    $folder = Join-Path $projectRoot $directory
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    $target = Join-Path $folder $name
    if (!(Test-Path -LiteralPath $target)) {
        Invoke-WebRequest -Uri "$url/$name" -OutFile "$target.download"
        Move-Item -LiteralPath "$target.download" -Destination $target
    }
}

foreach ($file in 'astronaut.png','coffee.png','camera.png','rocket.jpg','moon.png','coins.png','horse.png','hubble_deep_field.jpg','motorcycle_left.png','brick.png','grass.png','page.png') {
    Get-TestAsset $skimage 'build/quality-holdout' $file
}
Get-TestAsset $skimage 'build/visual-fixtures' 'chelsea.png'
foreach ($file in 'dog1.jpg','dog2.jpg') {
    Get-TestAsset $torchvision 'build/visual-fixtures' $file
}
