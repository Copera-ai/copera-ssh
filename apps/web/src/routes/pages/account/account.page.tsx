import { Laptop, LockKeyhole } from 'lucide-react';
import { useState } from 'react';
import {
  Page,
  SectionCard,
  SettingRow,
  TextAction,
} from 'src/components/common/page';
import { QueryView } from 'src/components/common/states';
import { Avatar } from 'src/components/common/visuals';
import { config } from 'src/config';
import { shortDate } from 'src/lib/format';
import { macDownloadUrl } from 'src/lib/links';
import { useMe } from 'src/queries/auth.queries';

import { PasswordDialog } from './password-dialog';
import { ProfileDialog } from './profile-dialog';

export function AccountPage() {
  const me = useMe();
  const [editing, setEditing] = useState(false);
  const [changingPassword, setChangingPassword] = useState(false);
  const brand = config.brand.name;

  return (
    <Page title="Account">
      <QueryView query={me}>
        {(user) => (
          <>
            <SectionCard>
              <div className="flex flex-wrap items-center gap-4">
                <Avatar
                  name={user.name}
                  className="size-12 rounded-full text-base"
                />
                <div className="min-w-0 flex-1">
                  <div className="truncate font-bold">{user.name}</div>
                  <div className="truncate text-muted-foreground">
                    {user.email} · member since {shortDate(user.createdAt)}
                  </div>
                </div>
                <TextAction onClick={() => setEditing(true)}>Change</TextAction>
              </div>
            </SectionCard>
            <ProfileDialog
              user={user}
              open={editing}
              onOpenChange={setEditing}
            />
          </>
        )}
      </QueryView>

      <SectionCard title="Security">
        <SettingRow
          title="Password"
          description="Change the password you sign in with. Other sessions are signed out."
          control={
            <TextAction tone="plain" onClick={() => setChangingPassword(true)}>
              Change password
            </TextAction>
          }
        />
        <SettingRow
          title="Encryption"
          description={
            me.data?.hasKeys
              ? 'Your encryption keys are set up. They live only on your Macs.'
              : `Not set up yet. Sign in to the ${brand} app on your Mac to create your keys.`
          }
        />
      </SectionCard>
      <PasswordDialog
        open={changingPassword}
        onOpenChange={setChangingPassword}
      />

      <SectionCard>
        <div className="flex flex-wrap items-center gap-x-4 gap-y-2">
          <span className="font-bold">Download {brand}:</span>
          <a
            href={macDownloadUrl}
            target="_blank"
            rel="noreferrer"
            className="inline-flex items-center gap-1.5 font-semibold text-primary underline underline-offset-4 hover:opacity-75"
          >
            <Laptop className="size-4" />
            macOS
          </a>
        </div>
      </SectionCard>

      <SectionCard>
        <div className="flex gap-4">
          <span className="grid size-10 shrink-0 place-items-center rounded-[10px] bg-primary/12 text-primary">
            <LockKeyhole className="size-5" />
          </span>
          <div className="space-y-2 text-muted-foreground">
            <p className="font-bold text-foreground">
              Your vaults are end-to-end encrypted
            </p>
            <p>
              Hosts, keys, passwords and snippets are encrypted on your Mac
              before they are synced. This server, and this website, only ever
              see sealed data: they cannot read it and hold no keys to open it.
            </p>
            <p>
              That is why this portal manages your account, devices, vault
              members and invitations, but shows no vault contents. Open the{' '}
              {brand} app on your Mac to use them.
            </p>
          </div>
        </div>
      </SectionCard>
    </Page>
  );
}
