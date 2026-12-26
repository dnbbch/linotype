from pathlib import Path

app = Path(defines["app"])
files = [str(app)]
symlinks = {"Applications": "/Applications"}
icon = str(app / "Contents/Resources/ChromeFlow.icns")
window_rect = ((150, 150), (460, 216))
icon_locations = {app.name: (118, 92), "Applications": (342, 92)}
icon_size = 100
text_size = 14
format = "UDZO"
