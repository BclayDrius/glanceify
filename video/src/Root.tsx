import { Composition } from "remotion";
import { Intro, FPS, TOTAL } from "./Composition";

export const RemotionRoot: React.FC = () => (
  <>
    <Composition id="GlanceifyIntro" component={Intro} durationInFrames={TOTAL} fps={FPS} width={1920} height={1080} />
    <Composition id="GlanceifyIntroVertical" component={Intro} durationInFrames={TOTAL} fps={FPS} width={1080} height={1920} />
  </>
);
