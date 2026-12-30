set -euo pipefail
app=Payload/RazSwipe.app
mkdir -p "$app"
plutil -lint Info.plist
cp Info.plist "$app/"
swift Icon.swift
icons=Assets.xcassets/AppIcon.appiconset
mkdir -p "$icons"
cp RS.png RS-dark.png "$icons/"
echo '{"info":{"author":"xcode","version":1}}' > Assets.xcassets/Contents.json
cat > "$icons/Contents.json" <<'JSON'
{"images":[
{"filename":"RS.png","idiom":"universal","platform":"ios","size":"1024x1024"},
{"filename":"RS-dark.png","idiom":"universal","platform":"ios","size":"1024x1024","appearances":[{"appearance":"luminosity","value":"dark"}]}
],"info":{"author":"xcode","version":1}}
JSON
xcrun actool Assets.xcassets --compile "$app" --app-icon AppIcon --platform iphoneos --minimum-deployment-target 16.0 --target-device iphone --output-partial-info-plist "$PWD/icons.plist" --warnings --errors
/usr/libexec/PlistBuddy -c "Merge icons.plist" "$app/Info.plist"
test -s "$app/Assets.car"
plutil -convert xml1 "$app/Info.plist"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
curl -fsSL --retry 3 https://github.com/opencv/opencv/releases/download/4.11.0/opencv-4.11.0-ios-framework.zip -o cv.zip
echo '1e83edcd3e482228f5c2348a7ceafd72efd614b6578e68f610cd0898c6df95d1  cv.zip' > cv.sha
shasum -a 256 -c cv.sha
unzip -q cv.zip
curl -fsSL --retry 3 https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_detection_yunet/face_detection_yunet_2023mar.onnx -o "$app/detect.onnx"
curl -fsSL --retry 3 https://media.githubusercontent.com/media/opencv/opencv_zoo/main/models/face_recognition_sface/face_recognition_sface_2021dec.onnx -o "$app/face.onnx"
echo "8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4  $app/detect.onnx" | shasum -a 256 -c -
echo "0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79  $app/face.onnx" | shasum -a 256 -c -
for m in face_recognition_sface face_detection_yunet; do
  curl -fsSL --retry 3 https://raw.githubusercontent.com/opencv/opencv_zoo/main/models/$m/LICENSE -o "$app/$m-LICENSE.txt"
done
curl -fsSL --retry 3 https://raw.githubusercontent.com/opencv/opencv/4.11.0/LICENSE -o "$app/OpenCV-LICENSE.txt"
cat > Faces.h <<'HEADER'
#ifdef __cplusplus
extern "C"
#endif
int RSFaces(const char *det, const char *rec, const unsigned char *rgba,int w,int h,float *out,int capacity);
HEADER
cat > Faces.cpp <<'CPP'
#include "Faces.h"
#include <opencv2/core.hpp>
#include <opencv2/objdetect/face.hpp>
#include <opencv2/imgproc.hpp>
#include <mutex>
#include <cstring>
int RSFaces(const char *det,const char *rec,const unsigned char *rgba,int w,int h,float *out,int capacity) {
    static std::mutex lock;
    std::lock_guard<std::mutex> hold(lock);
    try {
        static auto detector=cv::FaceDetectorYN::create(det,"",cv::Size(640,640),0.8f);
        static auto model=cv::FaceRecognizerSF::create(rec,"");
        cv::Mat input(h,w,CV_8UC4,(void*)rgba),bgr,faces;
        cv::cvtColor(input,bgr,cv::COLOR_RGBA2BGR);
        detector->setInputSize(bgr.size());
        detector->detect(bgr,faces);
        int n=0;
        for(int i=0;i<faces.rows && n<capacity;i++){
            if(faces.at<float>(i,2)<32)continue;
            cv::Mat crop,feature;
            model->alignCrop(bgr,faces.row(i),crop);
            model->feature(crop,feature);
            if(feature.total()!=128 || feature.type()!=CV_32F)return -2;
            cv::normalize(feature,feature);
            std::memcpy(out+128*n,feature.ptr<float>(),128*sizeof(float)); ++n;
        }
        return n;
    } catch(...) {return -1;}
}
CPP
xcrun --sdk iphoneos clang++ -std=c++17 -target arm64-apple-ios16.0 -isysroot "$sdk" -F. -O2 -c Faces.cpp -o Faces.o
xcrun --sdk iphoneos swiftc -swift-version 5 -parse-as-library -sdk "$sdk" -target arm64-apple-ios16.0 -O RazSwipe.swift -import-objc-header Faces.h Faces.o -F. -framework opencv2 -lc++ -lz -framework Accelerate -framework CoreMedia -framework CoreVideo -framework AVFoundation -framework AssetsLibrary -framework QuartzCore -framework AudioToolbox -framework VideoToolbox -framework CoreGraphics -framework UIKit -framework CoreImage -framework ImageIO -framework Metal -Xlinker -dead_strip -o "$app/RazSwipe"
codesign --force --sign - "$app"
codesign --verify "$app"
zip -qr RazSwipe.ipa Payload
unzip -t RazSwipe.ipa
