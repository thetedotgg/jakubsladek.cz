/**
 * i18n Configuration for jakubsladek.cz
 * Add new languages by extending the arrays/maps below.
 */

export const i18nConfig = {
    defaultLocale: 'cs',
    locales: ['cs', 'en'],

    // URL path prefixes — default locale has no prefix (served at root)
    pathMap: {
        cs: '',
        en: '/en',
    },

    // <html lang="..."> values
    langMap: {
        en: 'en',
        cs: 'cs',
    },

    // <meta property="og:locale"> values
    ogLocaleMap: {
        en: 'en_US',
        cs: 'cs_CZ',
    },

    // Domain — used for canonical URLs and hreflang
    domain: 'https://jakubsladek.cz',
};
