import { getBackend } from './backend';

export const list = async () => (await getBackend()).devices.list();
export const remove = async (id: string) =>
  (await getBackend()).devices.remove(id);
export const signOutAll = async () => (await getBackend()).devices.signOutAll();

export * as DevicesService from './devices.service';
