/**
 * Catalog character documents.
 *
 * Port of `backend/src/models/catalog.rs`.
 *
 * Verified against the live Rust oracle: `GET /api/v1/catalog` returns
 * `is_premium` / `is_starter` in snake_case.
 */

/** `bson::DateTime` on the Rust side; a UTC-millisecond `Date` here. */
export type CatalogDate = Date;

export interface Character {
  /** `#[serde(rename = "_id")] pub id` */
  _id: string;
  name: string;
  category: string;
  image: string;
  prompt: string;
  is_premium: boolean;
  is_starter: boolean;
  sort_order: number;
  created_at: CatalogDate;
}

/** `CharacterPublic` — no `sort_order`, no `created_at`, and `_id`→`id`. */
export interface CharacterPublic {
  id: string;
  name: string;
  category: string;
  image: string;
  prompt: string;
  is_premium: boolean;
  is_starter: boolean;
}

/** `impl From<&Character> for CharacterPublic`. */
export function characterPublicView(character: Character): CharacterPublic {
  return {
    id: character._id,
    name: character.name,
    category: character.category,
    image: character.image,
    prompt: character.prompt,
    is_premium: character.is_premium,
    is_starter: character.is_starter,
  };
}