# 🚀 Jakub Sládek - Portfolio Website

Welcome to my corner of the web! This is the source code for my professional portfolio website, where I showcase my work as a Web & App Developer. Built with modern technologies and a dash of creativity! ✨

## 🌟 Features

- 🎨 Modern, clean design with dark mode support
- 📱 Fully responsive layout
- ⚡ Lightning-fast performance with Vite
- 🎭 Smooth animations and transitions
- 🎯 SEO optimized
- 🔄 Automated deployments via Coolify

## 🛠️ Tech Stack

- [Vite](https://vitejs.dev/) - Next Generation Frontend Tooling
- [TailwindCSS](https://tailwindcss.com/) - Utility-first CSS framework
- [PostCSS](https://postcss.org/) - CSS transformation tool

## 🚀 Getting Started

### Prerequisites

- Node.js (v14 or higher)
- npm or yarn

### Installation

1. Clone the repository
```bash
git clone https://github.com/thetedotgg/jakubsladek.cz.git
cd jakubsladek.cz
```

2. Install dependencies
```bash
npm install
# or
yarn install
```

3. Start the development server
```bash
npm run dev
# or
yarn dev
```

4. Open your browser and visit `http://localhost:3000`

## 🏗️ Building for Production

```bash
npm run build
# or
yarn build
```

The built files will be in the `dist` directory.

## 🌐 Deployment

The site is built to be deployed on any static hosting platform. Simply upload the contents of the `dist` directory after building.

## 📝 License

This project is open source and available under the [MIT License](LICENSE).

## 🤝 Contact

Feel free to reach out if you have any questions or just want to connect!

## 🚢 Deploy (QXP)

```bash
bash deploy/release.sh preview                     # https://jakubsladek-next.qxp1.com (noindex)
bash deploy/release.sh production                  # https://jakubsladek.cz, only a commit on origin/main
bash deploy/release.sh production --sha <full SHA> # explicit commit from another origin branch (= HEAD)
bash deploy/release.sh <preview|production> --rollback  # back to the previous verified version
```

Production deploys require owner approval. The script builds `dist/` locally (Node 24), builds a pinned
nginx image on the server and updates its own Coolify service. Preview adds `X-Robots-Tag: noindex, nofollow`
and a noindex meta tag; after a production deploy the script fails if the page has noindex or robots.txt
blocks the whole site. If the new version does not come up, the server script returns the service to the
previous one. The temporary Coolify API token comes from a private helper kept outside this repository
(`~/.config/jakubsladek-deploy/coolify_token.py` or `$COOLIFY_TOKEN_HELPER`).

---

Made with ❤️ by Jakub Sládek
