# Glanceify intro video (Remotion)

```bash
npm i
# voiceover: any TTS; this one used VoiceStudio. Put the result at public/voz.wav
voicestudio speak --voice "<your voice>" --engine omnivoice --language Spanish --text-file guion.txt -o public/voz.wav
npx remotion render GlanceifyIntro out/glanceify-intro.mp4
npx remotion render GlanceifyIntroVertical out/glanceify-intro-vertical.mp4
```

Screens come from demo mode (`Glanceify --demo`), so they contain no real data.
