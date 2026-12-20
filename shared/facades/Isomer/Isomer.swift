// `Isomer` as an application imports it: Isomer's Isomer module (IsomerPortable), re-exported.
// Isomer's own modules import IsomerPortable itself. On Apple an app's compiled
// feature reaches IsomerPortable through an import alias instead of this façade.

@_exported import IsomerPortable
