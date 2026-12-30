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
python3 -m venv face-env
source face-env/bin/activate
pip -q install "coremltools==8.3.0" "numpy==1.26.4" "onnx==1.17.0" "protobuf==4.25.6" "opencv-python-headless==4.11.0.86"
python - "$app/face.onnx" <<'PY'
import sys, onnx, cv2, numpy as np, coremltools as ct
from coremltools.models import datatypes
from coremltools.models.neural_network import NeuralNetworkBuilder
g=onnx.load(sys.argv[1]).graph
w={t.name:onnx.numpy_helper.to_array(t) for t in g.initializer}
b=NeuralNetworkBuilder([("pixels",datatypes.Array(3,112,112))],[("embedding",datatypes.Array(128))],use_float_arraytype=True)
p="pixels"
for i,n in enumerate(g.node):
    op=n.op_type
    if op=='Dropout': continue
    name="layer"+str(i)
    dest="embedding" if i==len(g.node)-1 else "value"+str(i)
    args=dict(name=name,input_name=p,output_name=dest)
    a={t.name:onnx.helper.get_attribute_value(t) for t in n.attribute}
    v=[w[t] for t in n.input[1:]]
    if op in ("Sub","Mul"):
        b.add_scale(W=np.array([1.0],dtype=np.float32) if op=="Sub" else v[0],b=-v[0] if op=="Sub" else None,has_bias=op=="Sub",**args)
    elif op=="Conv":
        out,ch,h,k=v[0].shape
        top,left,bottom,right=a['pads']
        b.add_convolution(kernel_channels=ch,output_channels=out,height=h,width=k,stride_height=a['strides'][0],stride_width=a['strides'][1],border_mode="valid",groups=a['group'],W=v[0].transpose(2,3,1,0),b=None,has_bias=False,padding_top=top,padding_left=left,padding_bottom=bottom,padding_right=right,**args)
    elif op=="BatchNormalization":
        b.add_batchnorm(channels=len(v[0]),gamma=v[0],beta=v[1],mean=v[2],variance=v[3],epsilon=a['epsilon'],**args)
    elif op=="PRelu": b.add_activation(non_linearity="PRELU",params=v[0].flatten(),**args)
    elif op=="Flatten": b.add_flatten(mode=0,**args)
    elif op=="Gemm": b.add_inner_product(W=v[0],b=v[1],input_channels=v[0].shape[1],output_channels=128,has_bias=True,**args)
    else: raise ValueError(op)
    p=dest
m=ct.models.MLModel(b.spec,compute_units=ct.ComputeUnit.CPU_ONLY)
m.save('SFace.mlmodel')
ref=cv2.FaceRecognizerSF.create(sys.argv[1],"")
for seed in range(3):
    image=np.random.default_rng(seed).integers(0,256,(112,112,3),dtype=np.uint8)
    x=ref.feature(image).flatten()
    y=m.predict({"pixels":np.ascontiguousarray(image[:,:,::-1].transpose(2,0,1),dtype=np.float32)})["embedding"].flatten()
    cos=float((x@y)/(np.linalg.norm(x)*np.linalg.norm(y)))
    print("SFace parity",cos)
    assert cos>0.999
PY
xcrun coremlcompiler compile SFace.mlmodel "$app"
test -d "$app/SFace.mlmodelc"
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
cat > Faces.mm <<'CPP'
#include "Faces.h"
#include <opencv2/core.hpp>
#include <opencv2/objdetect/face.hpp>
#include <opencv2/imgproc.hpp>
#include <mutex>
#include <cstring>
#import <CoreML/CoreML.h>
static bool coreFeature(cv::Mat& crop, cv::Mat& feature) {
    static MLModel *net = []() -> MLModel * {
        NSURL *url = [[NSBundle mainBundle] URLForResource:@"SFace" withExtension:@"mlmodelc"];
        if(!url) return nil;
        MLModelConfiguration *config = [MLModelConfiguration new];
        config.computeUnits = MLComputeUnitsCPUAndNeuralEngine;
        return [MLModel modelWithContentsOfURL:url configuration:config error:nullptr];
    }();
    if (!net) return false;
    MLMultiArray *data = [[MLMultiArray alloc] initWithShape:@[@3,@112,@112] dataType:MLMultiArrayDataTypeFloat32 error:nullptr];
    if (!data) return false;
    float *buf = (float*)data.dataPointer;
    for(int y=0;y<112;y++)for(int x=0;x<112;x++)for(int c=0;c<3;c++)
        buf[c*12544+y*112+x]=crop.at<cv::Vec3b>(y,x)[2-c];
    MLDictionaryFeatureProvider *inData = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{@"pixels":data} error:nullptr];
    if(!inData) return false;
    id<MLFeatureProvider> result = [net predictionFromFeatures:inData error:nullptr];
    MLMultiArray *v=[result featureValueForName:@"embedding"].multiArrayValue;
    if(v.count!=128) return false;
    feature.create(1,128,CV_32F);
    for(int i=0;i<128;i++)feature.at<float>(0,i)=[v[i] floatValue];
    return cv::checkRange(feature) && cv::norm(feature)>0;
}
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
            if (!coreFeature(crop,feature)) model->feature(crop,feature);
            if(feature.total()!=128 || feature.type()!=CV_32F)return -2;
            cv::normalize(feature,feature);
            std::memcpy(out+128*n,feature.ptr<float>(),128*sizeof(float)); ++n;
        }
        return n;
    } catch(...) {return -1;}
}
CPP
xcrun --sdk iphoneos clang++ -fobjc-arc -std=c++17 -target arm64-apple-ios16.0 -isysroot "$sdk" -F. -O2 -c Faces.mm -o Faces.o
xcrun --sdk iphoneos swiftc -swift-version 5 -parse-as-library -sdk "$sdk" -target arm64-apple-ios16.0 -O RazSwipe.swift -import-objc-header Faces.h Faces.o -F. -framework CoreML -framework opencv2 -lc++ -lz -framework Accelerate -framework CoreMedia -framework CoreVideo -framework AVFoundation -framework AssetsLibrary -framework QuartzCore -framework AudioToolbox -framework VideoToolbox -framework CoreGraphics -framework UIKit -framework CoreImage -framework ImageIO -framework Metal -Xlinker -dead_strip -o "$app/RazSwipe"
codesign --force --sign - "$app"
codesign --verify "$app"
zip -qr RazSwipe.ipa Payload
unzip -t RazSwipe.ipa
