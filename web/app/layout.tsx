import type { Metadata, Viewport } from "next";
import { Newsreader, IBM_Plex_Sans, IBM_Plex_Mono } from "next/font/google";
import { Providers } from "./providers";
import { Header } from "@/components/Header";
import { Footer } from "@/components/Footer";
import "./globals.css";

/**
 * Three families, each with a job:
 *   Newsreader     — display and every on-chain numeral. A real serif is what
 *                    stops the page reading as another generic Inter dashboard.
 *   IBM Plex Sans  — UI copy.
 *   IBM Plex Mono  — eyebrows, addresses, chips, code.
 *
 * Self-hosted by next/font at build time: no runtime request to Google, which
 * also means no layout shift and no third-party dependency in the critical path.
 */
const newsreader = Newsreader({
  subsets: ["latin"],
  display: "swap",
  style: ["normal", "italic"],
  weight: ["400", "500", "600"],
  variable: "--font-newsreader"
});

const plexSans = IBM_Plex_Sans({
  subsets: ["latin"],
  display: "swap",
  weight: ["400", "500", "600"],
  variable: "--font-plex-sans"
});

const plexMono = IBM_Plex_Mono({
  subsets: ["latin"],
  display: "swap",
  weight: ["400", "500", "600"],
  variable: "--font-plex-mono"
});

export const metadata: Metadata = {
  metadataBase: new URL("https://rwa-protocol.vercel.app"),
  title: {
    default: "RWA Protocol — a dollar that earns, equities that compound",
    template: "%s · RWA Protocol"
  },
  description:
    "USDR is a par-stable dollar backed by USDG and lending yield. RWAX gives you exposure to a curated basket of tokenized equities. Two tranches, one protocol, built natively on Robinhood Chain.",
  applicationName: "RWA Protocol",
  openGraph: {
    title: "RWA Protocol",
    description:
      "A par-stable dollar backed by USDG, and an equity claim on a basket of tokenized stocks. Built on Robinhood Chain.",
    type: "website"
  },
  twitter: { card: "summary_large_image", title: "RWA Protocol" },
  robots: { index: true, follow: true }
};

export const viewport: Viewport = {
  themeColor: "#f4f1e9",
  width: "device-width",
  initialScale: 1
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html
      lang="en"
      className={`${newsreader.variable} ${plexSans.variable} ${plexMono.variable}`}
    >
      <body className="min-h-dvh">
        <Providers>
          <a
            href="#main"
            className="sr-only focus:not-sr-only focus:fixed focus:left-4 focus:top-4 focus:z-50 focus:rounded-field focus:bg-brand focus:px-4 focus:py-2 focus:text-on-brand"
          >
            Skip to content
          </a>
          <Header />
          <main id="main">{children}</main>
          <Footer />
        </Providers>
      </body>
    </html>
  );
}
