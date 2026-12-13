import { RefreshCcw } from 'lucide-react';
import { Pill } from 'src/components/common/visuals';

export function RotationPill() {
  return (
    <Pill
      tone="warning"
      icon={RefreshCcw}
      title="A member left or was removed. The owner's Mac app replaces the vault key on its next sync."
    >
      Key rotation pending
    </Pill>
  );
}
