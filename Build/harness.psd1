@{
    # Settings for the shared pwsh-module-ci harness; see its consumer guide for every key.
    # Any key the harness does not know stops the build, so a misspelt setting cannot be silently ignored.

    # PS.GitHub publishes to the PowerShell Gallery with publish-gallery.yml, so the harness also checks
    # the manifest metadata the Gallery shows (Tags, LicenseUri). Needs pwsh-module-ci v2.5.0 or later.
    GalleryReadiness = $true
}
