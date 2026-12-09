/**
 * User-owned custom characters.
 *
 * Port of `backend/src/models/user_character.rs`, including the
 * `image_url: Option<Option<String>>` update shape, which distinguishes
 * "not supplied" (leave alone) from "supplied as null" (clear the image).
 */

/** `bson::DateTime` on the Rust side; a UTC-millisecond `Date` here. */
export type UserCharacterDate = Date;

export interface UserCharacter {
  /** `#[serde(rename = "_id")] pub id` */
  _id: string;
  user_id: string;
  name: string;
  prompt: string;
  /** `#[serde(default)]` */
  image_url: string | null;
  is_favorite: boolean;
  created_at: UserCharacterDate;
  updated_at: UserCharacterDate;
}

export interface UserCharacterPublic {
  id: string;
  name: string;
  prompt: string;
  image_url: string | null;
  is_favorite: boolean;
  created_at: UserCharacterDate;
  updated_at: UserCharacterDate;
}

/** `impl From<&UserCharacter> for UserCharacterPublic`. */
export function userCharacterPublicView(character: UserCharacter): UserCharacterPublic {
  return {
    id: character._id,
    name: character.name,
    prompt: character.prompt,
    image_url: character.image_url,
    is_favorite: character.is_favorite,
    created_at: character.created_at,
    updated_at: character.updated_at,
  };
}

/** `CreateUserCharacterBody` — `image_url` is a plain optional value. */
export interface CreateUserCharacterBody {
  name: string;
  prompt: string;
  image_url?: string | null;
}

/**
 * `UpdateUserCharacterBody`.
 *
 * `image_url` is `string | null | undefined`: `undefined` = field absent (leave
 * it), `null` = explicitly clear it, a string = set it. This mirrors Rust's
 * `Option<Option<String>>` and is the only place in the codebase where the
 * distinction matters, so the union is deliberately explicit rather than
 * collapsed by a helper.
 */
export interface UpdateUserCharacterBody {
  name?: string;
  prompt?: string;
  image_url?: string | null;
  is_favorite?: boolean;
}

/** The document form written to Mongo, honouring `skip_serializing_if`. */
export type UserCharacterDocument = Omit<UserCharacter, 'image_url'> & {
  image_url?: string;
};

/** Decode a stored document; absent optional keys read back as `null`. */
export function userCharacterFromDocument(document: UserCharacterDocument): UserCharacter {
  return {
    _id: document._id,
    user_id: document.user_id,
    name: document.name,
    prompt: document.prompt,
    image_url: document.image_url ?? null,
    is_favorite: document.is_favorite,
    created_at: document.created_at,
    updated_at: document.updated_at,
  };
}