/**
 * The Valdi apps' native module (benchmarks/README.md): the canned
 * database's queries, and the bench host's three calls. Kotlin on Android,
 * Objective-C on iOS.
 *
 * @ExportModule
 */

/**
 * A row of the list.
 *
 * @ExportModel
 */
export interface ContactRow {
  id: number;
  name: string;
  company: string;
}

/**
 * A contact's details.
 *
 * @ExportModel
 */
export interface ContactCard {
  name: string;
  phone: string;
  email: string;
  company: string;
  city: string;
}

/** Every contact whose first, last or full name starts with `prefix`, by last then first name. */
export function contacts(prefix: string): ContactRow[];

/** Up to five full names starting with `prefix`: the autocomplete. */
export function suggestions(prefix: string): string[];

export function detail(id: number): ContactCard;

export function contentReady(): void;

export function begin(kind: string): void;

export function changed(kind: string): void;
