import { Composition } from "remotion";
import { Show, MAIN, SOCIAL, FPS, Timing } from "./Composition";
import tbm from "./timing.barclay_main.json";
import tbs from "./timing.barclay_social.json";
import trm from "./timing.rub_main.json";
import trs from "./timing.rub_social.json";

const mk = (id: string, t: Timing, vertical: boolean, audio: string) => (
  <Composition
    key={id}
    id={id}
    component={() => <Show timing={t} items={vertical ? SOCIAL : MAIN} vertical={vertical} audio={audio} />}
    durationInFrames={Math.round((t.total + 0.4) * FPS)}
    fps={FPS}
    width={vertical ? 1080 : 1920}
    height={vertical ? 1920 : 1080}
  />
);

export const RemotionRoot: React.FC = () => (
  <>
    {mk("Main", tbm as Timing, false, "barclay_main.wav")}
    {mk("Social", tbs as Timing, true, "barclay_social.wav")}
    {mk("MainRub", trm as Timing, false, "rub_main.wav")}
    {mk("SocialRub", trs as Timing, true, "rub_social.wav")}
  </>
);
