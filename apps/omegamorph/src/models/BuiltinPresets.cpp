#include "BuiltinPresets.h"

#include <iterator>

namespace {

struct BuiltinDefinition
{
    const char *id;
    const char *name;
    const char *shortPrompt;
    const char *prompt;
    const char *image;
    const char *thumbnail;
    const char *modelFamily;
    const char *kind;
};

const BuiltinDefinition definitions[] = {
    { "lucy-restyle-pirates", "Pirates", "Change the scene to Pirates style",
      "Transform the image into Pirates of the Caribbean swashbuckling fantasy style while maintaining the same composition. Use weathered nautical browns and blues, supernatural green ghost effects and tropical Caribbean colors with golden treasure accents. Add water-damaged wooden ship textures, weathered pirate clothing with character-specific details and supernatural decay with ghostly material properties. Apply dramatic lantern and moonlight with supernatural transformation effects, reimagining the elements with historical pirate meets cursed treasure qualities while keeping the same overall arrangement.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-bee-hive", "Bee Hive", "Bee hive style",
      "Transform the image into a bee hive style with whimsical synthetic-2D animation while maintaining the original composition. Apply a color palette of warm yellows and rich browns reflecting organic honey and wax materials. Create soft, rounded shapes and playful designs with vibrant, saturated colors evoking a lively, bustling atmosphere. Use bright, cheerful lighting simulating sunlight filtering through the hive for a sense of warmth and activity while keeping all elements in their current positions.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-van-gogh", "Van Gogh", "Van Gogh painting style",
      "Transform the image into Van Gogh painting style while maintaining the same composition. Use vibrant, emotionally expressive yellows, blues and greens with complementary color contrasts and pure unmixed pigments. Create swirling, directional brushwork with thick impasto application that suggests physical dimension. Make lighting appear to radiate from within objects with halos and auras around light sources, reimagining the elements with passionate Post-Impressionist qualities while keeping the same overall arrangement.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-yellow-cartoon", "Yellow Cartoon", "Yellow Cartoon style",
      "Transform the image into The Simpsons animation style while maintaining the same composition. Use the iconic yellow skin tone with bright primary colors and suburban American color schemes in bold saturation. Apply flat cartoon rendering with bold outlines and simple shading techniques. Create bright television lighting with minimal shadows, keeping all elements in their original positions.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-cyborgs", "Cyborgs", "Cyborgs tech-noir style",
      "Transform the image into Terminator tech-noir style while maintaining the same composition. Use cold blue lighting for future scenes, warm human tones contrasted with metallic silver machine elements and electrical energy effects with blue-white intensity. Add hyperdetailed robotic components with exposed mechanical workings, battle-damaged cyborg elements revealing metal under flesh and post-apocalyptic environmental features. Apply harsh mechanical lighting emphasizing robotic elements with glowing red accents, reimagining the elements with technological horror qualities while keeping the same overall arrangement.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-manga", "Manga", "Black and white manga style",
      "Transform the image into black and white manga illustration style while maintaining the same composition. Use pure blacks, clean whites and varied gray tones achieved through screen tones and hatching techniques. Apply crisp ink lines with varying weights, detailed texture work through stippling and cross-hatching. Create high contrast lighting with dramatic shadows and bright highlights, keeping all elements in their original positions.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-animation", "Animation", "3D animation style",
      "Transform the image into Pixar 3D animation style while maintaining the same composition. Use carefully crafted color theory with warm family-friendly tones and cinematic color grading. Apply realistic 3D textures, advanced material shaders and subtle subsurface scattering effects. Create cinematic 3D lighting with realistic light behavior and atmospheric effects, keeping all elements in their original positions.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-golden-hour", "Golden Hour", "Golden hour sunset lighting",
      "Transform the image into golden hour style while maintaining the original composition. Apply warm tones with soft lighting that creates long shadows. Enhance the image with warm golden and orange hues throughout. Create a serene, tranquil atmosphere typical of sunset lighting while keeping all elements in their current positions.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-ghibli-inspired", "Ghibli Inspired", "Studio Ghibli watercolor style",
      "Transform the image into Studio Ghibli style with hand-painted watercolor-like visuals while maintaining the same composition. Apply fine lines with soft shading and warm pastel colors in greens, blues and oranges with low saturation. Add delicate watercolor textures, gentle brushstrokes and subtle paper grain. Use soft diffused natural lighting reminiscent of light filtering through shoji screens, keeping all elements in their original positions.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-war-zone", "War Zone", "Post-apocalyptic style",
      "Transform the image into Mad Max post-apocalyptic style while maintaining the same composition. Use harsh desert oranges and yellows, desaturated dusty neutrals and night scenes illuminated by fire with high contrast. Add rust-covered vehicular modifications with practical mechanical detail, makeshift clothing and armor from salvaged materials and barren wasteland environmental elements. Apply harsh desert lighting with silhouettes against vast wasteland horizons, reimagining the elements with brutal survival qualities while keeping the same overall arrangement.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-zombies", "Zombies", "Horror video game zombie style",
      "Transform the image into a synthetic-3D horror video game style featuring stylized zombies while maintaining the original composition. Apply exaggerated features with high detail and texture that highlight decayed, undead elements. Use a color palette of muted earth tones with pops of eerie greens and purples. Add dramatic lighting with high contrast and deep shadows for a suspenseful, mysterious atmosphere while keeping all elements in their current positions.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-k-pop", "K-pop", "K-pop hyper-polished aesthetic",
      "Apply K-pop style with vibrant hyper-polished aesthetic, perfectly styled performers, coordinated fashion-forward outfits, candy-colored pastels alongside bold neons, immaculate styling with glossy skin, and flawless soft-focus lighting",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-mythic", "Mythic", "Norse mythology style",
      "Transform the image into God of War game style while maintaining the same composition. Use cold Nordic blues and whites, rich wooden browns and divine gold accents with blood-red highlights. Add weathered leather and metal with intricate Norse knotwork, godly artifacts with magical properties and massive environmental scale elements. Apply dramatic cinematic lighting emphasizing character moments and epic scale, reimagining the elements with a Norse mythological action aesthetic while keeping the same overall arrangement.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-wild-west", "Wild West", "Wild West style",
      "Transform the image into Red Dead Redemption Western game style while maintaining the same composition. Use warm dusty earth tones with golden hour lighting, weathered browns and tans for frontier elements and natural greens for wilderness areas. Add weathered leather and denim with appropriate aging, wooden structures with detailed grain and wear patterns and natural environments with ecological detail. Apply dramatic lighting with stunning sunsets and atmospheric weather effects, reimagining the elements with an American frontier aesthetic while keeping the same overall arrangement.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-sci-fi-anime", "Sci-fi Anime", "Sci-fi animation style",
      "Transform the image into Rick and Morty animation style while maintaining the same composition. Combine sci-fi colors with earth tones featuring portal greens, space blues and alien color schemes in vivid saturation. Add sci-fi technology textures, interdimensional effect work and adult animation detail levels. Apply dynamic sci-fi lighting with portal effects and alien illumination, keeping all elements in their original positions.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-classic-anime", "Classic Anime", "Classic anime style",
      "Transform the image into Naruto anime style while maintaining the same composition. Use earth tones with ninja blues, forest greens and warm orange accents in moderate saturation. Combine traditional anime techniques with subtle texture work representing fabric and natural materials. Apply natural outdoor lighting mixed with mystical chakra effects, keeping all elements in their original positions.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-blocky", "Blocky", "Blocky style",
      "Transform the image into a Minecraft-inspired blocky 3D style with pixelated visual design while maintaining the original composition. Apply distinct cubic shapes throughout. Use a clean, consistent color palette dominated by stone grays, browns, and whites. Create smooth, pixel-consistent textures with low-resolution detail. Add bright, even lighting for an open, constructive atmosphere while keeping all elements in their current positions.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-football", "Football", "American football style",
      "Transform the image into American football style with powerful, armored athletic elements. Apply team-specific uniform colors with bold primary hues against green field background. Add football leather grain textures, helmet sheen details, grass-stained jersey effects, and player exertion elements. Use dramatic stadium lighting creating strong contrasts with harsh shadows. Maintain the subject's position while incorporating football action characteristics. Create an intense, gritty atmosphere filled with tension and explosive athleticism.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-picasso", "Picasso", "Picasso Cubist style",
      "Transform the image into Picasso Cubist style while maintaining the same composition. Use flat, bold hues of blues, reds and earth tones applied in geometric patches with strong black outlines. Create flattened surfaces with angular planes that break traditional perspective rules, revealing multiple viewpoints simultaneously. Apply non-naturalistic, symbolic lighting rather than representational, reimagining the elements with fragmented, multi-perspective Cubist qualities while keeping the same overall arrangement.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-super-hero", "Super Hero", "Superhero style",
      "Transform the image into Marvel Cinematic Universe superhero style while maintaining the same composition. Use character-specific signature colors, location-specific color grading and vibrant energy effect colors with high saturation. Add practical superhero costumes with functional detailing, urban environments with appropriate destruction physics and magical/technological effects with distinctive visual signatures. Apply dynamic action lighting emphasizing heroic moments with dramatic highlights, reimagining the elements with colorful optimistic superhero qualities while keeping the same overall arrangement.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-restyle-neon-nostalgia", "Neon Nostalgia", "Cyberpunk neon anime style",
      "Transform the image into a cyberpunk anime style with neon colors and vibrant contrasts while maintaining the original composition. Apply a color palette of electric blues, pinks, and purples against a dark, rainy backdrop. Make surfaces appear reflective and wet with shimmering reflections. Create an intense, moody atmosphere with dynamic lighting to evoke an urban, futuristic aesthetic while keeping all elements in their current positions.",
      "", "", "lucy-restyle", "restyle" },
    { "lucy-animated", "Animated", "Restyle to animated",
      "Restyle to animated movie", "", "animated.jpg", "lucy", "short" },
    { "lucy-hair-on-fire", "Hair on Fire", "Add fire on the person's hair",
      "Add fire on the person's hair", "", "fire.png", "lucy", "short" },
    { "lucy-green-slime", "Green Slime", "Add bright green slime down my head",
      "Add bright green slime down my head", "", "slime.jpg", "lucy", "short" },
    { "lucy-shoulder-parrot", "Shoulder Parrot", "Add a colorful parrot on the person's shoulder",
      "Add a colorful parrot on the person's shoulder", "", "shoulder-parrot.jpg", "lucy", "short" },
    { "lucy-rene-decart", "René Decart", "Turn into René Decart",
      "Replace the person with René Decart, mature man with dark curled hair, trimmed beard and mustache, wearing a black 17th-century doublet and white collar, subtle facial lines, natural skin texture, contemplative expression, softly lit portrait ambiance.",
      "rene-descartes.webp", "", "lucy", "short" },
    { "lucy-claymation", "Claymation", "Restyle to Claymation",
      "Restyle to Claymation", "", "claymation.jpg", "lucy", "short" },
    { "lucy-capybara", "Capybara", "Turn into a Capybara",
      "Substitute the people with a capybara, which has smooth light-brown fur, a rounded relaxed body, small dark eyes, a blunt snout, and short rounded ears.",
      "capybara.webp", "", "lucy", "short" },
    { "lucy-alien", "Alien", "Replace all the people with an alien caracter",
      "Replace all the people with an alien character", "alien.webp", "", "lucy", "short" },
    { "lucy-tuxedo", "Tuxedo", "Change the person's clothes to the tuxedo from the reference",
      "Change the person's clothes to the tuxedo from the reference", "tuxedo.webp", "", "lucy", "short" },
    { "lucy-coat", "Coat", "Add the coat from the reference to the person",
      "Add the coat from the reference to the person", "coat.webp", "", "lucy", "short" },
    { "lucy-blonde-bob", "Blonde Bob", "Blonde bob hairstyle",
      "Change the person's hair to blonde bob hairstyle", "", "blonde-bob.jpg", "lucy", "short" },
    { "lucy-albert-stylestein", "Albert Stylestein", "Turn the person into Albert Einstein",
      "Substitute the person with an elderly man, which has wild white hair, a prominent mustache, wrinkles, and is wearing a tweed jacket, a vest, a white shirt, and a patterned bow tie.",
      "albert-stylestein.jpeg", "", "lucy", "character" },
    { "lucy-character-capybara", "Capybara", "Turn the person into a Capybara",
      "Substitute the people with a capybara, which has smooth light-brown fur, a rounded relaxed body, small dark eyes, a blunt snout, and short rounded ears.",
      "capybara.webp", "", "lucy", "character" },
    { "lucy-statue-of-liberty", "Statue of Liberty", "Turn the person into the Statue of Liberty",
      "Transform the person into the Statue of Liberty, complete with oxidized copper green patina, flowing robe with sculpted drapery, classic spiked crown, raised torch in hand, weathered metallic texture, soft daylight, full-body view, monumental presence",
      "", "", "lucy", "character" },
    { "lucy-politician-1", "Politician 1", "Turn the person into a president",
      "Replace the person with Donald Trump, mature male, distinct blond hair, formal navy suit, red tie, expressive facial features, realistic skin tone textures, confident posture, crisp clothing folds, detailed lighting, natural shadowing",
      "", "", "lucy", "character" },
    { "lucy-politician-2", "Politician 2", "Turn the person into a former president",
      "Substitute the person with Joe Biden, which has short gray hair, blue eyes, and is wearing a navy blue suit, a light blue collared shirt, and a striped tie with yellow and blue",
      "", "", "lucy", "character" },
    { "lucy-anime-businessman", "Anime Businessman", "Turn the person into an Anime Businessman",
      "Substitute the person with an anime style businesswoman, which features long, flowing pink hair, a white collared shirt, a red tie, a dark fitted suit jacket, a short dark skirt, and sheer dark hosiery.",
      "anime-businessman.png", "", "lucy", "character" },
    { "lucy-your-grandma", "Your Grandma", "Turn the person into Your Grandma",
      "Substitute the person with a grandma, which has soft gray hair tied in a loose bun, gentle wrinkles, warm eyes, and is wearing a cozy cardigan over a simple blouse.",
      "grandma.png", "", "lucy", "character" },
    { "lucy-character-tuxedo", "Tuxedo", "Dress the person in a Tuxedo",
      "Change the outfit to a classic black tuxedo with a satin lapel, crisp white dress shirt, black bow tie, tailored fit, subtle pocket square, soft fabric textures, formal trousers, polished shoes, even lighting, elegant ambiance",
      "", "", "lucy", "character" },
    { "lucy-wedding-dress", "Wedding Dress", "Dress the person in a Wedding Dress",
      "Change the outfit to a white wedding dress with lace sleeves, flowing satin skirt, delicate embroidery, gentle sheen, fitted bodice, long train, soft natural lighting, floral accents, subtle sparkle, classic bridal silhouette, full-length view",
      "", "", "lucy", "character" },
    { "lucy-felix-the-cat", "Felix the Cat", "Turn the person into Felix the Cat",
      "Substitute the people with a black cat character, which has large white eyes, a wide grin, a yellow bow tie, and a crossbody satchel",
      "felix-the-cat.png", "", "lucy", "character" },
    { "lucy-chicken", "Chicken", "Turn the person into a Chicken",
      "Replace the person with a plump chicken, smooth white feathers, bright red comb and wattles, prominent beak, sturdy yellow legs, subtle feather texture, natural posture, daylight illumination, centered in the frame",
      "", "", "lucy", "character" },
    { "lucy-character-rene-decart", "René Decart", "Turn the person into René Decart",
      "Replace the person with René Decart, mature man with dark curled hair, trimmed beard and mustache, wearing a black 17th-century doublet and white collar, subtle facial lines, natural skin texture, contemplative expression, softly lit portrait ambiance.",
      "rene-descartes.webp", "", "lucy", "character" },
    { "lucy-grass-head", "Grass Head", "Give the person a Grass Head",
      "Substitute the person with a figure that has a glass terrarium head, which contains soil, rocks, moss, and small plants, wearing a futuristic black jacket with neon-pink piping and glossy textured panels.",
      "grass-head.png", "", "lucy", "character" },
    { "lucy-chad-fox", "Chad Fox", "Turn the person into Chad Fox",
      "Substitute the person with a muscular fox, which has orange fur, green eyes, and is wearing a tight black v-neck t-shirt",
      "chad-fox.png", "", "lucy", "character" },
    { "lucy-unfortunate-model", "Unfortunate Model", "Turn the person into the Unfortunate Model",
      "Substitute the person with an awkward teenage boy, which has short light-brown hair neatly combed to the side, visible braces on his teeth, pale skin, and a stiff, uneasy smile. He is wearing a red plaid sweater vest over a light blue collared shirt, giving a slightly outdated, nerdy school-portrait look.",
      "unfortunate-model.jpg", "", "lucy", "character" },
    { "lucy-vton-knit-sweater", "Knit Sweater", "White ribbed turtleneck",
      "Substitute the subject shirt with a chunky white ribbed turtleneck sweater with a relaxed fit and balloon sleeves.",
      "garments/knit-sweater.webp", "", "lucy-vton", "garment" },
    { "lucy-vton-denim-jacket", "Denim Jacket", "Classic blue denim jacket",
      "Substitute the subject shirt with a classic blue denim jacket featuring two chest pockets and a slightly distressed finish.",
      "garments/denim-jacket.webp", "", "lucy-vton", "garment" },
    { "lucy-vton-trench-coat", "Trench Coat", "Beige trench coat",
      "Substitute the subject outfit with a beige trench coat with a belted waist and oversized sleeves, featuring a classic collar and functional shoulder straps.",
      "garments/trench-coat.webp", "", "lucy-vton", "garment" },
    { "lucy-vton-black-blazer", "Black Blazer", "Black blazer over turtleneck",
      "Substitute the subject shirt with a fitted black turtleneck and add a tailored black blazer with a structured fit to the person's upper body.",
      "garments/black-blazer.webp", "", "lucy-vton", "garment" }
};

static_assert(std::size(definitions) == 51);

QString assetPath(const char *path)
{
    const QString value = QString::fromUtf8(path);
    return value.isEmpty() ? QString() : QStringLiteral("qrc:/presets/") + value;
}

}

QVector<PresetEntry> builtInPresets()
{
    QVector<PresetEntry> entries;
    entries.reserve(static_cast<qsizetype>(std::size(definitions)));
    for (const BuiltinDefinition &definition : definitions) {
        PresetEntry entry;
        entry.id = QString::fromUtf8(definition.id);
        entry.name = QString::fromUtf8(definition.name);
        entry.shortPrompt = QString::fromUtf8(definition.shortPrompt);
        entry.prompt = QString::fromUtf8(definition.prompt);
        entry.imageUrl = assetPath(definition.image);
        entry.thumbnailUrl = assetPath(definition.thumbnail);
        entry.modelFamily = QString::fromUtf8(definition.modelFamily);
        entry.kind = QString::fromUtf8(definition.kind);
        entry.mode = entry.modelFamily == QStringLiteral("lucy-vton")
                         ? QStringLiteral("garment")
                         : (entry.kind == QStringLiteral("character") || !entry.imageUrl.isEmpty())
                               ? QStringLiteral("character")
                               : QStringLiteral("prompt");
        entry.source = QStringLiteral("builtin");
        entry.visibility = QStringLiteral("private");
        entry.syncState = QStringLiteral("builtin");
        entries.append(std::move(entry));
    }
    return entries;
}
