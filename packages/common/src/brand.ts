/**
 * Placeholder brand values. The single source of truth is brand/brand.json;
 * apps read that file at build or boot time. Code identifiers (package
 * names, crypto labels, keychain services) never change with the brand.
 */
export interface Brand {
  name: string;
  slug: string;
  bundleId: string;
  urlScheme: string;
  repo: string;
  supportUrl: string;
}

export const brand: Brand = {
  name: "Copera SSH",
  slug: "copera-ssh",
  bundleId: "ai.copera.ssh",
  urlScheme: "copera-ssh",
  repo: "Copera-ai/copera-ssh",
  supportUrl: "https://github.com/Copera-ai/copera-ssh",
};
