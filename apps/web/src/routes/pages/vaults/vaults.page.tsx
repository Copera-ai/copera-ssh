import type { Vault } from '@termio/common';
import { ChevronRight, KeyRound, Lock, Users } from 'lucide-react';
import { Link } from 'react-router';
import { ListRow, Page, SectionCard } from 'src/components/common/page';
import { EmptyState, QueryView } from 'src/components/common/states';
import { IconTile, Pill } from 'src/components/common/visuals';
import { ROLE_LABELS } from 'src/components/vaults/roles';
import { RotationPill } from 'src/components/vaults/rotation-pill';
import { config } from 'src/config';
import { useVaults } from 'src/queries/vaults.queries';

/** Personal first, then shared vaults by name. */
const byKindThenName = (a: Vault, b: Vault) =>
  a.kind === b.kind
    ? a.name.localeCompare(b.name)
    : a.kind === 'personal'
      ? -1
      : 1;

export function VaultsPage() {
  const vaults = useVaults();
  const brand = config.brand.name;

  return (
    <Page
      title="Vaults"
      description="Vaults you own or were invited to. Their contents open only in the Mac app."
    >
      <SectionCard>
        <QueryView
          query={vaults}
          isEmpty={(list) => list.length === 0}
          empty={
            <EmptyState
              icon={KeyRound}
              title="No vaults yet"
              description={`Sign in to the ${brand} app on your Mac: it creates your personal vault. Shared vaults are created there too, then managed here.`}
            />
          }
        >
          {(list) => (
            <ul className="flex flex-col gap-3">
              {[...list].sort(byKindThenName).map((vault) => (
                <li key={vault.id}>
                  <Link
                    to={`/vaults/${vault.id}`}
                    className="block rounded-2xl outline-none transition-shadow hover:shadow-[0_0_0_2px_var(--color-primary)] focus-visible:ring-[3px] focus-visible:ring-ring"
                  >
                    <VaultRow vault={vault} />
                  </Link>
                </li>
              ))}
            </ul>
          )}
        </QueryView>
      </SectionCard>
    </Page>
  );
}

function VaultRow({ vault }: { vault: Vault }) {
  const personal = vault.kind === 'personal';
  return (
    <ListRow
      leading={<IconTile icon={personal ? Lock : Users} />}
      title={
        <>
          <span className="truncate font-medium">{vault.name}</span>
          <Pill tone={personal ? 'neutral' : 'primary'}>
            {personal ? 'Personal' : 'Shared'}
          </Pill>
          {vault.rotationPending && <RotationPill />}
        </>
      }
      subtitle={
        <>
          {ROLE_LABELS[vault.me.role]} ·{' '}
          {vault.memberCount === 1
            ? '1 member'
            : `${vault.memberCount} members`}
        </>
      }
      trailing={<ChevronRight className="size-5 text-muted-foreground" />}
    />
  );
}
