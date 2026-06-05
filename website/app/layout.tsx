import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  metadataBase: new URL("https://gocode.app"),
  title: "GoCode — Code keeps moving.",
  description:
    "Launch real coding jobs from your phone. GoCode connects to your self-hosted coding-agent server, runs autonomous loops, reviews with Sentinel, and notifies you when work completes — while you're in meetings, travelling, or away from your desk.",
  icons: {
    icon: "/favicon.ico",
    apple: "/apple-touch-icon.png",
  },
  openGraph: {
    title: "GoCode — Code keeps moving.",
    description:
      "Launch real coding jobs from your phone. Autonomous loops, Sentinel review, cross-device notify, self-hosted & per-user isolated.",
    images: ["/brand/og_image_1200x630.png"],
    type: "website",
  },
  twitter: {
    card: "summary_large_image",
    title: "GoCode — Code keeps moving.",
    description:
      "Launch real coding jobs from your phone. Autonomous loops, Sentinel review, cross-device notify.",
    images: ["/brand/og_image_1200x630.png"],
  },
};

export default function RootLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
