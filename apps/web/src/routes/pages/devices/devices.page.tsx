import { useQueryClient } from '@tanstack/react-query';
import type { Device } from '@termio/common';
import { Globe, KeyRound, Laptop, MonitorSmartphone } from 'lucide-react';
import { useState } from 'react';
import { toast } from 'sonner';
import { ConfirmDialog } from 'src/components/common/confirm-dialog';
import {
  ListRow,
  Page,
  SectionCard,
  TextAction,
} from 'src/components/common/page';
import { EmptyState, QueryView } from 'src/components/common/states';
import { IconTile, Pill } from 'src/components/common/visuals';
import { config } from 'src/config';
import { errorMessage } from 'src/lib/api-error';
import { timeAgo } from 'src/lib/format';
import { queryKeys } from 'src/lib/query-keys';
import { endSession } from 'src/lib/session';
import {
  useDevices,
  useRemoveDevice,
  useSignOutAll,
} from 'src/queries/devices.queries';

export function DevicesPage() {
  const queryClient = useQueryClient();
  const devices = useDevices();
  const removeDevice = useRemoveDevice();
  const signOutAll = useSignOutAll();
  const [target, setTarget] = useState<Device | null>(null);
  const [confirmAll, setConfirmAll] = useState(false);
  const others = devices.data?.filter((d) => !d.current && d.signedIn) ?? [];

  const remove = (device: Device) =>
    removeDevice.mutateAsync(device.id, {
      onSuccess: () => {
        if (device.current) {
          endSession();
          toast.success('This browser was signed out');
          return;
        }
        toast.success(`${device.name} was signed out`);
        void queryClient.invalidateQueries({ queryKey: queryKeys.devices });
      },
      onError: (error) => toast.error(errorMessage(error)),
    });

  const revokeOthers = () =>
    signOutAll.mutateAsync(undefined, {
      onSuccess: ({ revoked }) => {
        toast.success(
          revoked === 1
            ? 'Signed out 1 other session'
            : `Signed out ${revoked} other sessions`,
        );
        void queryClient.invalidateQueries({ queryKey: queryKeys.devices });
      },
      onError: (error) => toast.error(errorMessage(error)),
    });

  return (
    <Page
      title="Devices"
      description="Browsers and Macs signed in to your account, most recent first."
    >
      <SectionCard
        title="Devices"
        action={
          <TextAction
            disabled={others.length === 0}
            onClick={() => setConfirmAll(true)}
          >
            Sign out all other sessions
          </TextAction>
        }
      >
        <QueryView
          query={devices}
          isEmpty={(list) => list.length === 0}
          empty={
            <EmptyState
              icon={MonitorSmartphone}
              title="No devices"
              description="Devices appear here when they sign in."
            />
          }
        >
          {(list) => (
            <ul className="flex flex-col gap-3">
              {list.map((device) => (
                <li key={device.id}>
                  <DeviceRow
                    device={device}
                    onSignOut={() => setTarget(device)}
                  />
                </li>
              ))}
            </ul>
          )}
        </QueryView>
      </SectionCard>

      <ConfirmDialog
        open={target !== null}
        onOpenChange={(open) => !open && setTarget(null)}
        title={
          target?.current
            ? 'Sign out this browser?'
            : `Sign out ${target?.name}?`
        }
        confirmLabel="Sign out"
        description={target ? <SignOutCopy device={target} /> : null}
        onConfirm={() => (target ? remove(target) : Promise.resolve())}
      />
      <ConfirmDialog
        open={confirmAll}
        onOpenChange={setConfirmAll}
        title="Sign out all other sessions?"
        confirmLabel="Sign out others"
        description={
          <p>
            Every other browser and Mac is signed out; this browser stays signed
            in. Macs keep their keys, so signing in there again opens your
            vaults without pairing.
          </p>
        }
        onConfirm={revokeOthers}
      />
    </Page>
  );
}

function DeviceRow({
  device,
  onSignOut,
}: {
  device: Device;
  onSignOut: () => void;
}) {
  const mac = device.platform === 'macos';
  return (
    <ListRow
      leading={<IconTile icon={mac ? Laptop : Globe} />}
      title={
        <>
          <span className="truncate">{device.name}</span>
          {device.current && <Pill tone="primary">This device</Pill>}
          {device.hasGrant && (
            <Pill
              tone="success"
              icon={KeyRound}
              title="This device holds your encryption keys"
            >
              Holds keys
            </Pill>
          )}
          {!device.signedIn && <Pill>Signed out</Pill>}
        </>
      }
      subtitle={
        <>
          {mac ? 'macOS app' : 'Browser'}
          {device.appVersion ? ` ${device.appVersion}` : ''} · Last active{' '}
          {timeAgo(device.lastSeenAt)}
        </>
      }
      trailing={
        <TextAction onClick={onSignOut}>
          {device.signedIn || device.hasGrant ? 'Sign out' : 'Remove'}
        </TextAction>
      }
    />
  );
}

function SignOutCopy({ device }: { device: Device }) {
  const brand = config.brand.name;
  if (device.current) {
    return <p>You will need to sign in again in this browser.</p>;
  }
  if (device.platform === 'macos' && device.hasGrant) {
    return (
      <>
        <p>
          This Mac is signed out and <strong>loses its keys</strong>: the copy
          of your encryption keys it holds is deleted from the server.
        </p>
        <p>
          To use it again, sign in to {brand} there and approve it from another
          Mac, or use your recovery key.
        </p>
      </>
    );
  }
  if (device.platform === 'macos') {
    return <p>This Mac is signed out and must sign in and pair again.</p>;
  }
  return <p>This browser session is signed out.</p>;
}
