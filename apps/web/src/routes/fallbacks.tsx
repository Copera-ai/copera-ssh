import { Spinner } from 'src/components/common/visuals';

export function ScreenFallback() {
  return (
    <div className="grid h-dvh place-items-center bg-background">
      <Spinner />
    </div>
  );
}

export function PageFallback() {
  return (
    <div className="grid min-h-[60vh] place-items-center">
      <Spinner />
    </div>
  );
}
