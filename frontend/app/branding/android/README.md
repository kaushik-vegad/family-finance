# Android launcher icons

Generated from `../icon.png` and `../icon_maskable.png`.

They are kept here because the Android project is created with
`flutter create` (see docs/RELEASE.md). Once `frontend/app/android` exists,
copy them in:

    cd frontend/app
    cp -r branding/android/mipmap-* android/app/src/main/res/
    cp branding/android/values/ic_launcher_background.xml \
       android/app/src/main/res/values/

`mipmap-anydpi-v26/ic_launcher.xml` makes the round and themed icons work on
Android 8 and later: the blue square is the background layer, the bars and the
dot are the foreground.
