cask "pinecone-gallery" do
  version "VERSION"
  sha256 "SHA256"

  url "https://github.com/hemkum/pinecone-gallery/releases/download/v#{version}/PineconeGallery-#{version}.zip"
  name "Pinecone Gallery"
  desc "Fast, minimal photo viewer that opens any folder without importing"
  homepage "https://github.com/hemkum/pinecone-gallery"

  depends_on macos: ">= :ventura"

  app "Pinecone Gallery.app"

  zap trash: [
    "~/Library/Preferences/io.github.hemkum.pinecone-gallery.plist",
    "~/Library/Saved Application State/io.github.hemkum.pinecone-gallery.savedState",
  ]
end
